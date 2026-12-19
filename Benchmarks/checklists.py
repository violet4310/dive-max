#!/usr/bin/env python3
"""Counterbalanced planning loops on an offline TodoMVC page and disjoint, public tables."""
from contextlib import contextmanager
from itertools import permutations
from pathlib import Path
from statistics import median
import argparse
import json
import random
import re
import runpy
import secrets
import subprocess
import time

HERE = Path(__file__).resolve().parent
ROOT = HERE.parent
D = runpy.run_path(str(HERE/"desk_pair.py"))
W = runpy.run_path(str(HERE/"web_compare.py"))
C, P, R = W["C"], W["P"], W["R"]
check, stamp, store, now = (W[k] for k in ("check","stamp","store","now"))
manifest = HERE/"checklist-pool.json"
catalog = json.loads(manifest.read_text())
compact_file = HERE/"checklist-compact.json"
wide = json.loads(compact_file.read_text())
check(all(catalog[k] == wide[k] for k in ("revision","questions")), "Changed compact sources")
check(catalog["tables"].keys().isdisjoint(wide["tables"]), "Shared source table")
pool = {**catalog["tables"], **wide["tables"]}
agents = W["AGENTS"]
ref = D["ref"]
table = ref["table"]
check(all(catalog[k] == table["META"][k] for k in ("revision","questions")), "Changed upstream questions")
check(pool.keys().isdisjoint(table["TABLES"]), "Reused table")
check(pool.keys().isdisjoint(json.loads((HERE/"reference-pool.json").read_text())["tables"]), "Reused reference")
ref["pool"].update(pool)
table["TABLES"].update(pool)
filters = ("All","Active","Completed")


def candidate():
    paths = [Path(__file__), manifest, compact_file, HERE/"desk_pair.py", HERE/"references.py", HERE/"web_compare.py"]
    paths.extend(ROOT/".build"/"todo"/x for x in ("index.html","app.css","app.bundle.js"))
    return dict(**C["candidate"](), room={p.name:P["digest"](p) for p in paths}, provider=R["MODEL"])


def sample(seed, compact=False, excluded=()):
    rng = random.Random(int(seed))
    candidates = (wide if compact else catalog)["tables"]
    check(set(excluded).issubset(candidates) and len(excluded)==len(set(excluded)), "Bad exclusions")
    names = sorted(set(candidates).difference(excluded))
    orders = list(permutations(agents))
    rng.shuffle(orders)
    tasks = []
    for name, order in zip(rng.sample(names, 6), orders):
        pair = rng.choice(pool[name]["pairs"])
        tasks.append(dict(kind="inline", mode="picture", table=name, ids=[p[0] for p in pair],
                          columns=[p[1] for p in pair], seed=rng.getrandbits(48),
                          initial=sorted(rng.sample(range(6), 2)), order=list(order)))
    return tasks


class Checklist(W["Page"]):
    """The webpage, action client and answer key live on separate sides of the protocol."""

    def __init__(self, proc, trial):
        self.process = proc
        self.started = self.score = self.allowed = None
        self.admissible = set()
        self.actions, self.events, self.frames, self.counts = [], [], [], []
        self.viewport = False
        self.goal = trial["goal"]
        self.read(trial["initial"])

    def read(self, command):
        R["give"](self.process,command)
        view = R["take"](self.process,time.monotonic()+12)
        # Derivatives never go to a client. The referee hashes its own
        # normalized image of the existing view, independently of the actor.
        self.allow_images(view,view.pop("historyID"))
        check(view["revision"] == len(self.actions) and set(view)=={"width","height","rows","jpeg","revision"},
              "Unexpected browser output")
        self.view = view
        self.frames.append(stamp(view))
        self.counts.append(len(view["rows"]))

    def snapshot(self):
        R["give"](self.process,{"score":True})
        return R["take"](self.process, time.monotonic()+6)


@contextmanager
def page_for(trial):
    env = dict(PATH="/usr/bin:/bin",CU_EVAL_TASK="checklist-referee")
    with subprocess.Popen([str(R["BIN"]),"--panel-check","--checklist-room"],cwd=ROOT,text=True,
                          env=env,stdin=subprocess.PIPE,stdout=subprocess.PIPE) as proc:
        try:
            yield Checklist(proc,trial)
        finally:
            if proc.poll() is None:
                proc.terminate()
                try:
                    proc.wait(2)
                except subprocess.TimeoutExpired:
                    proc.kill()


own = W["own"]


def run(task, agent, i, *, baseline=None):
    job, key = D["material"](task)
    trial = job["trial"]
    with page_for(trial) as page:
        if agent == "baseline":
            check(baseline is not None, "Missing prior build")
            result = own(page, True, binary=baseline)
        else:
            result = own(page, True) if agent=="dive" else R["peer_run"](agent,page,live=True)
        # Times use the shared input broker, before the WebKit score read.
        # These are not DOM timestamps or the time of an assistant reply.
        snapshot = page.snapshot()
        receipt = D["receipt"](job,key,task,dict(state=snapshot,domClockMS=page.events),"")
        receipt["inputMS"] = receipt.pop("domClockMS")
        del receipt["issue"]
        if baseline is not None and "details" in result:
            receipt["details"] = result["details"]
        return dict(agent=agent,index=i,**receipt,frames=page.frames,controls=[a["row"] for a in page.actions],
                    **{k:result[k] for k in ("requests","failed","missed","reason","refused")})


def trace(task, r):
    # Verify clicks against the evolving filtered row order. Grading uses
    # independently observed DOM events, not the client's claimed success.
    checked = set(task["initial"])
    current = "All"
    sheet = pool[task["table"]]["rows"]+1
    def visible():
        return [i for i in range(6) if current=="All" or (i in checked)==(current=="Completed")]
    for row, event in zip(r["controls"],r["events"]):
        targets = [*visible(), *filters]
        check(type(row) is int and 0<=row-sheet<len(targets) and targets[row-sheet]==event,"Click and DOM differ")
        if type(event) is int:
            checked.symmetric_difference_update({event})
        else:
            current = event
    check(r["rows"]==[[i,i in checked] for i in range(6)] and r["shown"]==visible()
          and r["filter"]==current,"Final state inconsistent with DOM events")


def verify(bundle, replay=False):
    tasks, lock, records = (bundle[k] for k in ("tasks","lock","records"))
    if lock.get("compact"):
        check(lock["candidate"]["room"][compact_file.name]==P["digest"](compact_file),"Changed compact pool")
    expected = sample(lock["seed"],lock.get("compact",False),lock.get("excluded",[]))
    check(bundle["commit"]==stamp([lock,tasks]) and tasks==expected, "Changed schedule")
    check(len(records)<=18 and lock["candidate"]["provider"]==R["MODEL"]
          and lock["candidate"]["room"][manifest.name]==P["digest"](manifest), "Wrong model, pool or count")
    verify_rows(tasks, records, replay)


def verify_rows(tasks, records, replay=False):
    # The three- and four-client schedules use the exact same referee.
    shared, common = {}, {}
    for (i,agent,task),r in zip(W["jobs"](tasks),records):
        check(r["agent"]==agent and r["index"]==i,"Changed order")
        first=(r["input"],r["key"])
        check(shared.setdefault(i,first)==first,"Changed question or key")
        controls=r["controls"]
        check(len(controls)==len(r["events"])==len(r["inputMS"])<=18,"Missing event")
        check(len(r["frames"])==len(controls)+1,"Missing observation")
        check(0<=r["requests"]<=32 and 0<=r["failed"] and 0<=r["missed"]
              and r.get("refused",0)>=0,"Request budget")
        for j,frame in enumerate(r["frames"]):
            path=(i,tuple(controls[:j]))
            check(re.fullmatch("[0-9a-f]{64}",frame) and common.setdefault(path,frame)==frame,"Unequal views")
        trace(task,r)
        check(D["grade"](task,dict(r,issue="",domClockMS=r["inputMS"]))==r["grade"],"Wrong grade")
        if replay:
            job,key = D["material"](task)
            with page_for(job["trial"]) as page:
                page.begin()
                for j,row in enumerate(controls):
                    page.respond(dict(op="click",text="",revision=j,row=row))
                actual = D["receipt"](job,key,task,dict(state=page.snapshot(),domClockMS=r["inputMS"]),"")
                check(page.frames==r["frames"] and all(actual[k]==r[k] for k in
                    ("input","key","events","rows","shown","filter","grade")),"Source, images or DOM changed")


def report(records, roster=agents):
    for agent in roster:
        rs = [r for r in records if r["agent"]==agent]
        passed = [r for r in rs if r["grade"]["passed"]]
        print(agent, len(passed), "/", len(rs), "goal", sum(r["grade"]["objective"] for r in rs),
              "requests",sum(r["requests"] for r in rs),"errors",sum(r["failed"] for r in rs),
              "local rejections",sum(r["refused"] for r in rs) if all("refused" in r for r in rs) else "unknown")
    common = {i for i in {r["index"] for r in records}
              if {r["agent"] for r in records if r["index"]==i and r["grade"]["passed"]}==set(roster)}
    if common:
        print("Common",len(common),{a:median(r["inputMS"][-1] for r in records if r["agent"]==a
                                             and r["index"] in common) for a in roster})


def smoke():
    # Only fabricated data for transport and layout development.
    rows = ["River", "Forest", "Coast", "Meadow", "Hills", "Bay"]
    trial = dict(goal="Set the checklist to show all entries that need attention.",
                 initial=dict(sheet=[f"Region | {i} | " + "A"*70 for i in range(25)], rows=rows,completed=[2,3]))
    with page_for(trial) as page:
        page.begin()
        for j,row in enumerate([25,33]):
            page.respond(dict(op="click",text="",row=row,revision=j))
        view = page.snapshot()
        check(view["events"]==["River","Completed"] and view["shown"]==["River","Coast","Meadow"]
              and view["rows"]==[[k,i in (0,2,3)] for i,k in enumerate(rows)], "Hidden row check")
    with page_for(trial) as page:
        receipt = own(page,False)
        check(receipt["requests"]>0 and not receipt["failed"] and not receipt["refused"], "Broker transport")
        check(page.snapshot()["events"]==[], "Invalid demo output triggered a click")
    print("PASS · offline fixture, actual browser clicks, hidden rows and shared mock broker")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("name")
    parser.add_argument("--compact",action="store_true",help="use disjoint sources with wider columns")
    parser.add_argument("--exclude",action="append",default=[],type=Path,help="omit every source from a completed bundle")
    modes=parser.add_mutually_exclusive_group(required=True)
    for switch in ("prepare","smoke","freeze","next","report","replay"):
        modes.add_argument("--"+switch, action="store_true")
    args=parser.parse_args()
    if args.prepare:
        return table["prepare"]()
    if args.smoke:
        return smoke()
    if args.replay:
        bundle=json.loads(Path(args.name).read_text())
        verify(bundle,replay=True)
        print("PASS · source, replayed images, DOM, grades")
        return report(bundle["records"])
    check(re.fullmatch("[a-z0-9-]{1,40}",args.name),"Run name")
    folder=ROOT/".build"/("checklist-"+args.name)
    if args.freeze:
        pins=candidate()
        excluded=set()
        for file in args.exclude:
            previous=json.loads(file.read_text())
            verify(previous)
            check(len(previous["records"])==18,"Exclude only a complete prior batch")
            excluded.update(t["table"] for t in previous["tasks"])
        check(len((wide if args.compact else catalog)["tables"].keys()-excluded)>=6, "Need six unseen tables")
        folder.mkdir(mode=0o700)
        store(folder/"candidate.json",pins)
        lock=dict(at=now(),candidate=pins,seed=str(secrets.randbits(128)),
                  compact=args.compact,excluded=sorted(excluded))
        tasks=sample(lock["seed"],args.compact,lock["excluded"])
        store(folder/"schedule.json",dict(tasks=tasks,lock=lock,commit=stamp([lock,tasks])))
        print("Frozen",stamp([lock,tasks]),pins["binary"])
        return
    bundle=json.loads((folder/"schedule.json").read_text())
    records=[json.loads(p.read_text()) for p in sorted(folder.glob("[0-9][0-9].json"))]
    bundle["records"]=records
    verify(bundle)
    if args.report:
        check(len(records)==18,"Incomplete series")
        store(folder/"report.json",bundle)
        return report(records)
    check(candidate()==bundle["lock"]["candidate"],"Candidate changed")
    check(len(records)<18,"Already complete")
    i,agent,task=list(W["jobs"](bundle["tasks"]))[len(records)]
    n=len(records)+1
    store(folder/f"{n:02}.started",dict(agent=agent,index=i,at=now()))
    print("START",n,i,agent,flush=True)
    r=run(task,agent,i)
    store(folder/f"{n:02}.json",r)
    records.append(r)
    verify(bundle)
    print("END",n,i,agent,r["grade"],r["reason"],r["inputMS"],"requests",r["requests"],"failed",r["failed"])


if __name__=="__main__":
    main()
