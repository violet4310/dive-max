#!/usr/bin/env python3
"""Counterbalance two compiled clients and two upstream loops on disjoint tables."""
from pathlib import Path
from collections import Counter
import argparse
import json
import random
import re
import runpy
import secrets
import subprocess

HERE = Path(__file__).resolve().parent
ROOT = HERE.parent
C = runpy.run_path(str(HERE/"checklists.py"))
W, P, R = (C[k] for k in ("W","P","R"))
check, stamp, now, store = (C[k] for k in ("check","stamp","now","store"))
manifest = HERE/"revision-pool.json"
read = lambda path: json.loads(path.read_bytes())
metadata = read(manifest)
tables = metadata["tables"]
table = C["table"]
check(all(metadata[k] == table["META"][k] for k in ("questions","revision")), "Changed upstream source")
check(set(tables).isdisjoint(table["TABLES"]), "Previously used table")
check(set(tables).isdisjoint(read(HERE/"reference-pool.json")["tables"]), "Previously used excerpt")
for target in (C["pool"], C["ref"]["pool"], table["TABLES"]):
    target.update(tables)
agents = ("baseline", "dive", "freefall", "opensky")
baseline = ROOT/".build/baseline/DiveMax"


def candidate():
    pins = C["candidate"]()
    pins["room"].update({p.name:P["digest"](p) for p in [manifest, Path(__file__)]})
    pins["baseline"] = P["digest"](baseline)
    check(pins["baseline"] != pins["binary"], "Use the previously frozen debug binary for the baseline")
    return pins


def roster(lock):
    return agents[:2] if lock.get("pair") else agents


def draw(seed, *, pair=False, exclude=()):
    # Each block as large as the roster uses each position once per agent, and each
    # ordered pair of neighbours exactly once. No client gets the first
    # (potentially cold) request for every item.
    rng = random.Random(int(seed))
    order = []
    check(len(set(exclude)) == len(exclude) and set(exclude).issubset(tables), "Invalid exclusions")
    members = agents[:2] if pair else agents
    n = len(members)
    for _ in range(8//n):
        a = list(members)
        rng.shuffle(a)
        runs = [[a[(i+j)%n] for j in ([0,1] if pair else [0,1,3,2])] for i in range(n)]
        rng.shuffle(runs)
        order.extend(runs)
    tasks = []
    for path, sequence in zip(rng.sample(sorted(set(tables)-set(exclude)),len(order)),order):
        questions = rng.choice(tables[path]["pairs"])
        tasks.append(dict(kind="inline",mode="picture",table=path,ids=[q for q,_ in questions],
                          columns=[column for _,column in questions],seed=rng.getrandbits(48),
                          initial=sorted(rng.sample(range(6),2)),order=sequence))
    return tasks


def verify(bundle, *, replay=False, partial=False):
    lock, tasks, records = (bundle[k] for k in ("lock","tasks","records"))
    check(bundle["commit"] == stamp([lock,tasks]) and tasks == draw(lock["seed"], pair=lock.get("pair",False), exclude=lock.get("exclude",[])), "Different draw")
    pins = lock["candidate"]
    check(pins["room"][manifest.name] == P["digest"](manifest) and pins["provider"] == R["MODEL"],
          "Wrong data or provider")
    check(pins["binary"] != pins["baseline"] and all(re.fullmatch("[0-9a-f]{64}",pins[x])
          for x in ("binary","baseline")), "Missing build identifiers")
    pending = [dict(t) for t in tasks]
    if "blocked" in bundle:
        # An upstream fixture can fail to reproduce a requested label
        # before any agent receives input. Retain the whole draw. Keep
        # such positions visible and exclude the entire four-way group.
        blocked = bundle["blocked"]
        first = blocked["firstStart"]
        n = blocked["index"]
        check(not lock.get("pair") and 0 <= n < len(tasks) and first["index"] == n and first["agent"] == tasks[n]["order"][0]
              and blocked["slots"] == list(range(4*n+1,4*n+5))
              and blocked["reason"] == "initial-label-mismatch"
              and re.fullmatch("[0-9a-f]{64}",blocked["launcherSHA"]), "Invalid startup evidence")
        pending[n]["order"] = []
        if replay:
            trial = C["D"]["material"](tasks[n])[0]["trial"]
            # The pinned app's HTML encoder omits a terminator after
            # escaping apostrophes. Confirm the affected row, not just
            # the absence of a working browser.
            check(any(re.search("'[0-9A-Fa-f]",v) for v in trial["initial"]["rows"]),
                  "Missing affected label")
            startup = subprocess.run(
                [str(R["BIN"]), "--panel-check", "--checklist-room"], cwd=ROOT,
                env=dict(PATH="/usr/bin:/bin", CU_EVAL_TASK="checklist-referee"),
                input=json.dumps(trial["initial"])+"\n", text=True, capture_output=True, timeout=12)
            check(startup.returncode == 1 and startup.stdout.strip() == "FAIL 未能初始化独立任务板",
                  "Could not reproduce the initial label mismatch")
    count = sum(len(t["order"]) for t in pending)
    check(len(records)<=count if partial else len(records)==count,"Missing client receipts")
    members = roster(lock)
    for offset in range(0,len(tasks),len(members)):
        seq = [task["order"] for task in tasks[offset:offset+len(members)]]
        check(all(set(col) == set(members) for col in zip(*seq)), "Unbalanced order")
        check(Counter(p for row in seq for p in zip(row,row[1:])) ==
              Counter((a,b) for a in members for b in members if a!=b), "Unbalanced predecessor")
    for r in records:
        if r["agent"] not in ("baseline","dive"):
            continue
        d = r["details"]
        check(d or r["reason"] in ("timeout","no-receipt"), "Missing diagnostics")
        if d:
            check(d["verified"] is (r["reason"]=="verified")
                  and all(type(d[k])==int and d[k]>=0 for k in ("elapsed","approvals","replans")),
                  "Invalid diagnostics")
    C["verify_rows"](pending, records, replay)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("name")
    parser.add_argument("--pair",action="store_true",help="Only compare the two local clients")
    parser.add_argument("--exclude",type=Path,help="Exclude all source tables from an earlier schedule")
    modes = parser.add_mutually_exclusive_group(required=True)
    for mode in ("prepare","freeze","next","report","replay"):
        modes.add_argument("--"+mode, action="store_true")
    args = parser.parse_args()
    if (args.pair or args.exclude) and not args.freeze:
        parser.error("Choose clients and sources before freezing")
    if args.prepare:
        return table["prepare"]()
    if args.replay:
        bundle = read(Path(args.name))
        verify(bundle,replay=True)
        return C["report"](bundle["records"],roster(bundle["lock"]))
    check(re.fullmatch("[a-z0-9-]{1,40}",args.name),"Run name")
    folder = ROOT/".build"/("revisions-"+args.name)
    if args.freeze:
        pins = candidate()
        exclude = []
        if args.exclude:
            previous = read(args.exclude)
            verify(previous)
            exclude = sorted(task["table"] for task in previous["tasks"])
        check(len(tables)-len(exclude)>=8, "Insufficient disjoint data")
        folder.mkdir(mode=0o700)
        store(folder/"candidate.json",pins)
        lock = dict(candidate=pins,seed=str(secrets.randbits(128)),at=now(),pair=args.pair,exclude=exclude)
        tasks = draw(lock["seed"],pair=args.pair,exclude=exclude)
        schedule = dict(lock=lock,tasks=tasks,commit=stamp([lock,tasks]))
        store(folder/"schedule.json",schedule)
        print("Frozen",len(tasks),"items",schedule["commit"])
        # Real page labels are part of the task. Check them before the
        # first paid request. Preserve a failed draw, never resample it.
        frames = []
        for index, task in enumerate(tasks):
            with C["page_for"](C["D"]["material"](task)[0]["trial"]) as page:
                frames.append(page.frames[0])
                print("Ready",index+1,flush=True)
        store(folder/"ready.json",dict(commit=schedule["commit"],frames=frames))
        return
    bundle = read(folder/"schedule.json")
    records = [read(path) for path in sorted(folder.glob("[0-9][0-9].json"))]
    bundle["records"] = records
    verify(bundle,partial=not args.report)
    if args.report:
        store(folder/"report.json",bundle)
        return C["report"](records,roster(bundle["lock"]))
    ready = read(folder/"ready.json")
    check(ready["commit"] == bundle["commit"] and len(ready["frames"]) == len(bundle["tasks"]),
          "The initial pages failed validation")
    check(candidate()==bundle["lock"]["candidate"],"Candidate changed during run")
    check(len(records)<len(bundle["tasks"])*len(roster(bundle["lock"])),"Already complete")
    i,agent,task = list(W["jobs"](bundle["tasks"]))[len(records)]
    n = len(records)+1
    store(folder/f"{n:02d}.started",dict(index=i,agent=agent,at=now()))
    print("START",n,"item",i+1,agent,flush=True)
    result = C["run"](task,agent,i,baseline=baseline)
    store(folder/f"{n:02d}.json",result)
    records.append(result)
    verify(bundle,partial=True)
    print("END",n,agent,result["grade"],result["reason"],result["inputMS"],
          "calls",result["requests"],"failed",result["failed"],"refused",result["refused"])


if __name__=="__main__":
    main()
