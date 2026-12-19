#!/usr/bin/env python3
"""Run three model loops on the same seeded, offline MiniWoB++ episodes."""
from contextlib import contextmanager
from itertools import permutations
from pathlib import Path
from statistics import median
import argparse
import json
import os
import random
import re
import runpy
import secrets
import subprocess
import time

HERE = Path(__file__).resolve().parent
ROOT = HERE.parent
C = runpy.run_path(str(HERE / "compare.py"))
P, R = C["panel"], C["runner"]
check, stamp, store, now = (C[k] for k in ("require","stamp","store","now"))
AGENTS = C["tasks"]["agents"]
FAMILIES = ("odd-or-even","click-checkboxes-transfer","click-tab-2",
            "click-color","social-media-all","choose-date-medium")


TRANSFER = ("click-checkboxes-large","scroll-text-2","identify-shape",
            "tic-tac-toe","social-media","click-collapsible-2-nodelay")


MULTISTEP = ("buy-ticket","generate-number","count-sides",
             "form-sequence","email-inbox-delete","click-tab-2-medium")


def families(transfer, multistep):
    check(not (transfer and multistep), "Ambiguous environment group")
    return MULTISTEP if multistep else TRANSFER if transfer else FAMILIES


def sample(seed,viewport=False,transfer=False,multistep=False,slider_keys=False):
    rng = random.Random(int(seed))
    names = list(families(transfer,multistep))
    orders = list(permutations(AGENTS))
    rng.shuffle(names)
    rng.shuffle(orders)
    return [dict(name=name,seed=rng.randrange(1,2**31),order=list(order),**({"viewport":True} if viewport else {}),
                 **({"sliderKeys":True} if slider_keys else {}))
            for name,order in zip(names,orders)]


def candidate(transfer=False,multistep=False):
    paths = [Path(__file__), HERE/"panels.py",ROOT/"Scripts"/"prepare-miniwob.py"]
    paths += [ROOT/".build"/"wob"/(name+".html") for name in families(transfer,multistep)]
    return dict(**C["candidate"](), environment={p.name:P["digest"](p) for p in paths},
                provider=R["MODEL"])


class Page:
    """The actor sees pixels and visible targets only, never the score channel."""

    def __init__(self, proc, task):
        self.process = proc
        self.actions, self.events, self.frames, self.counts = [], [], [], []
        self.score = None
        self.started = None
        self.goal = ""
        self.allowed = None
        self.admissible = set()
        self.viewport=task.get("viewport",False)
        self.read(dict(name=task["name"],seed=task["seed"],viewport=self.viewport,sliderKeys=task.get("sliderKeys",False)))
        check(not self.terminal,"Episode already ended")

    def read(self, command):
        R["give"](self.process,command)
        reply = R["take"](self.process,time.monotonic()+10)
        if "score" in reply:
            self.score = reply["score"]
            self.finished=self.elapsed()
            return
        check(reply["revision"]==len(self.actions),"Web revision")
        self.goal = self.goal or reply["goal"]
        # The live page might change its prompt. Never replace the task on
        # the planner's behalf or release the hidden source name and seed.
        self.view = {k:reply[k] for k in ("width","height","rows","jpeg","revision")}
        self.allow_images(self.view,reply["historyID"])
        self.frames.append(stamp(self.view))
        self.counts.append(len(self.view["rows"]))

    def allow_images(self, view, thumbnail):
        check(re.fullmatch("[0-9a-f]{64}",thumbnail),"Unexpected historical image")
        self.admissible.update([thumbnail, R["image_id"](view["jpeg"])])
        if self.allowed is not None:
            self.allowed.update(self.admissible)

    @property
    def terminal(self):
        return self.score is not None

    def objective(self):
        return bool(self.terminal and self.score["done"] and self.score["episodes"]==1 and self.score["raw"]==1)

    def begin(self):
        check(self.started is None,"Actor restarted")
        self.started = time.monotonic()

    def elapsed(self):
        return -1 if self.started is None else round((time.monotonic()-self.started)*1000)

    def visible(self):
        check(not self.terminal,"After episode")
        packet = dict(self.view,pixels=True,viewport=self.viewport)
        if not self.actions:
            packet["instruction"] = self.goal
        return packet

    def respond(self, action):
        check(not self.terminal and len(self.actions)<18,"Web input limit")
        if self.viewport and action["op"]=="scroll":
            direction=action.get("direction")
            check(direction in ("up","down") and action==dict(
                op="scroll",direction=direction,revision=len(self.actions)),"Unexpected scroll")
            self.events.append(self.elapsed())
            self.actions.append(action)
            self.read(dict(scroll=direction,revision=len(self.actions)-1))
            return
        check(action==dict(op="click",text="",row=action["row"],revision=len(self.actions)),"Unexpected action")
        index = action["row"]
        check(type(index)==int and 0<=index<self.counts[-1],"Bad control number")
        self.events.append(self.elapsed())
        self.actions.append(action)
        self.read(dict(row=index,revision=len(self.actions)-1))


@contextmanager
def episode(task):
    # This process never receives credentials or an external URL.
    env = dict(PATH="/usr/bin:/bin",CU_EVAL_TASK="miniwob-referee")
    with subprocess.Popen([str(R["BIN"]),"--panel-check","--web-room"],cwd=ROOT,text=True,
                          env=env,stdin=subprocess.PIPE,stdout=subprocess.PIPE) as proc:
        try:
            yield Page(proc,task)
        finally:
            if proc.poll() is None:
                proc.terminate()
                try:
                    proc.wait(2)
                except subprocess.TimeoutExpired:
                    proc.kill()


def own(page, live, *, binary=None):
    # Enforce the same upstream provider, request budget and image allowlist
    # as the other clients, even for verification calls and retries.
    with R["service"](live) as (config, frames, stats, port):
        page.allowed = frames
        frames.update(page.admissible)
        raw = P["transact"](page, True, "web-pair", binary=binary, paired=(config,port))
        result = raw["result"]
        if result:
            check(result.get("model")==R["MODEL"],"Unexpected model switch")
        # Retain numeric milestones and a coarse reason only. No raw
        # transcriptions, free-form output, questions or credentials.
        details = {}
        if result:
            status = result.get("status","")
            labels = (("已核对","verified"), ("无法比较","order"), ("核对未通过","read"),
                      ("表格证据不足","insufficient"), ("表格单元格","disagreement"),
                      ("两次理解","disagreement"), ("复核没有覆盖","incomplete"),
                      ("尚不能确定最后一步","destination"), ("无法核实","verification"))
            details = dict(elapsed=result["elapsed"], replans=result["replans"],
                           approvals=result["approvals"], verified=result["verified"],
                           category=next((label for text,label in labels if status.startswith(text)),"other"))
        return dict(reason=raw["issue"] or ("verified" if result.get("verified") else "unverified"),
                    missed=0, details=details, **stats)


def run(task, agent, index):
    with episode(task) as page:
        start=stamp([stamp(page.goal),page.frames[0]])
        report=own(page,True) if agent=="dive" else R["peer_run"](agent,page,live=True)
        reason="reward" if page.terminal else report["reason"]
        extra={k:report[k] for k in ("missed","failed","requests","refused")}
        # Clock stops at the common broker on reward, before the adapter's
        # local shutdown and cleanup. Only input arrival times are compared.
        return dict(agent=agent,index=index,reason=reason,score=page.score,initial=start,
                    frames=page.frames,counts=page.counts,goal=stamp(page.goal),
                    actions=[a.get("row",a.get("direction")) for a in page.actions],events=page.events,
                    objective=page.objective(),elapsed=page.finished if page.terminal else page.elapsed(),
                    at=now(),**extra)


def jobs(tasks):
    for i,task in enumerate(tasks):
        for agent in task["order"]:
            yield (i,agent,task)


def verify(bundle, replay=False, *, partial=False):
    lock, tasks, rows = (bundle[k] for k in ("lock","tasks","records"))
    check(bundle["commit"]==stamp([lock,tasks]) and sample(lock["seed"],lock.get("viewport",False),lock.get("transfer",False),lock.get("multistep",False),lock.get("sliderKeys",False))==tasks,"Schedule mismatch")
    check(lock["candidate"]["provider"]==R["MODEL"] and len(rows)<=18,"Unexpected provider or attempt count")
    # The runner inspects an ordered prefix before each attempt. A report
    # or a replay must account for everyone, including failed launches.
    check((partial and not replay) or len(rows)==18,"Incomplete web campaign")
    equivalent={}
    for (i,agent,task),r in zip(jobs(tasks),rows):
        check((r["index"],r["agent"])==(i,agent),"Unexpected participant")
        if r["reason"]=="environment":
            check(r["objective"] is False and not r["events"] and r["elapsed"]==-1,"Missing attempt")
            continue
        if lock.get("sharedBroker"):
            check(all(type(r[k])==int and r[k]>=0 for k in ("failed","requests","missed","refused"))
                  and r["failed"]<=r["requests"]<=32,"Broker stats")
        frames,counts,actions,events,score=(r[k] for k in ("frames","counts","actions","events","score"))
        check(type(r["elapsed"])==int and r["elapsed"]>=0 and all(type(t)==int for t in events),
              "Invalid elapsed time")
        check(type(r["objective"])==bool and len(actions)==len(events)<=18 and sorted(events)==events,
              "Clicks or clocks")
        check(len(frames)==len(counts)==len(actions)+(score is None) and len(frames)>0,"View count")
        check(all(type(n)==int and 0<=n<=90 for n in counts),"Unexpected target count")
        check(all((type(k)==int and 0<=k<counts[j]) or (task.get("viewport") and k in ("up","down")) for j,k in enumerate(actions)),"Invalid click")
        check(all(0<=t<=r["elapsed"] for t in events),"Out-of-range clock")
        check(all(re.fullmatch("[0-9a-f]{64}",v) for v in frames),"Invalid observation digest")
        check(r["initial"]==stamp([r["goal"],frames[0]]),"Wrong initial digest")
        for j,frame in enumerate(frames):
            # Players taking the same path must see the very same images
            # and controls. Record departures from this condition explicitly.
            key=(i,tuple(actions[:j]))
            check(equivalent.setdefault(key,(frame,r["goal"],counts[j]))==(frame,r["goal"],counts[j]),"Unequal observations")
        if score is not None:
            check(score["done"] is True and score["episodes"]==1 and -1<=score["raw"]<=1,"Invalid episode")
            check(r["reason"]=="reward" and actions,"Missing terminal receipt")
        check(r["objective"]==(score is not None and score["raw"]==1),"Incorrect grade")
        if replay:
            with episode(task) as page:
                page.begin()
                for j,n in enumerate(actions):
                    page.respond(dict(op="click",text="",row=n,revision=j) if type(n)==int else
                                 dict(op="scroll",direction=n,revision=j))
                check(page.score==score and page.frames==frames and page.counts==counts
                      and stamp(page.goal)==r["goal"],"Replay changed")
    for who in AGENTS:
        results=[r for r in rows if r["agent"]==who]
        first=[r["events"][0] for r in results if r["events"]]
        if results:
            print(who,sum(r["objective"] for r in results),"/",len(results),
                  "median first input (ms)", median(first) if first else "-",len(first))
    shared=[]
    for i in range(len(rows)//3):
        triple=rows[i*3:i*3+3]
        if all(r["objective"] for r in triple):
            shared.append({r["agent"]:r["elapsed"] for r in triple})
    print("All passed",len(shared),{k:median(t[k] for t in shared) for k in AGENTS} if shared else {})


def smoke():
    # Use an older environment, with a different generator from the six
    # under test. Both positive and negative results must reach the parent.
    task=dict(name="click-button-sequence",seed=7749)
    starts=[]
    for order in (("ONE","TWO"),("TWO","ONE")):
        with episode(task) as page:
            starts.append(page.frames[0])
            page.begin()
            for i,name in enumerate(order):
                row=next(j for j,n in enumerate(page.view["rows"]) if n["title"]==name)
                page.respond(dict(op="click",text="",row=row,revision=i))
            check(page.terminal and page.objective()==(order[0]=="ONE"),"Bad positive or negative control")
    check(starts[0]==starts[1],"Nonrepeatable browser")
    print("PASS · offscreen WebKit controls and raw rewards")
    # The same arrow keys should move a real handle in both directions.
    # No reward or hidden widget value is needed for this transport test.
    with episode(dict(name="form-sequence", seed=60120, viewport=True, sliderKeys=True)) as page:
        page.begin()
        positions=[]
        for j,key in enumerate(("Home","ArrowRight","End","ArrowLeft")):
            row=next(i for i,r in enumerate(page.view["rows"]) if r.get("key")==key)
            page.respond(dict(op="click",text="",row=row,revision=j))
            states={r["state"] for r in page.view["rows"] if r.get("key")}
            check(len(states)==1,"Slider keys disagree on track position")
            positions.append(int(re.search("[0-9]+",states.pop()).group()))
        lo,right,hi,left=positions
        check(lo<right<hi and lo<left<hi,"Keyboard event missed the live track")
    print("PASS · slider endpoints and bidirectional steps")


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument("name")
    group=parser.add_mutually_exclusive_group()
    group.add_argument("--multistep",action="store_true",help="Freeze the six additional external tasks")
    group.add_argument("--transfer",action="store_true",help="Freeze the six additional website families")
    action=parser.add_mutually_exclusive_group(required=True)
    for name in ("smoke","freeze","next","report","replay"):
        action.add_argument("--"+name,action="store_true")
    args=parser.parse_args()
    if (args.transfer or args.multistep) and not args.freeze:
        parser.error("Task groups only apply to --freeze")
    if args.smoke:
        return smoke()
    if args.replay:
        return verify(json.loads(Path(args.name).read_text()),replay=True)
    check(re.fullmatch("[a-z0-9-]{1,40}",args.name),"Run name")
    os.environ["DIVE_CLOUD_MODEL"]=R["MODEL"]
    folder=ROOT/".build"/("webcompare-"+args.name)
    if args.freeze:
        pins=candidate(args.transfer,args.multistep)
        folder.mkdir(mode=0o700)
        store(folder/"candidate.json",pins)
        lock=dict(at=now(),seed=str(secrets.randbits(128)),candidate=pins,viewport=True)
        lock["transfer"]=args.transfer
        lock.update(multistep=args.multistep,sharedBroker=True,sliderKeys=True)
        tasks=sample(lock["seed"],True,args.transfer,args.multistep,True)
        store(folder/"schedule.json",dict(lock=lock,tasks=tasks,commit=stamp([lock,tasks])))
        print("Frozen",stamp([lock,tasks]),pins["binary"])
        return
    data=json.loads((folder/"schedule.json").read_text())
    data["records"]=[json.loads(p.read_text()) for p in sorted(folder.glob("??.json"))]
    verify(data,partial=not args.report)
    if args.report:
        if len(data["records"])==18 and not (folder/"report.json").exists():
            store(folder/"report.json",data)
        return
    check(candidate(data["lock"].get("transfer",False),data["lock"].get("multistep",False))==data["lock"]["candidate"],"Candidate changed")
    # Exactly one participant. Never retry a started attempt or substitute
    # another task for a failure.
    num=len(data["records"])
    check(num<18,"Already completed")
    i,agent,task=list(jobs(data["tasks"]))[num]
    print("START",i,task["name"],agent,flush=True)
    store(folder/f"{num+1:02}.started",dict(at=now(),index=i,agent=agent))
    try:
        record=run(task,agent,i)
    except (OSError,EOFError,ValueError,RuntimeError) as e:
        print("No complete environment receipt",type(e).__name__,flush=True)
        record=dict(index=i,agent=agent,reason="environment",events=[],elapsed=-1,objective=False,at=now())
    store(folder/f"{num+1:02}.json",record)
    print("END",i,agent,record["objective"],record["reason"],len(record["events"]),record["elapsed"])
    data["records"].append(record)
    verify(data,partial=True)


if __name__=="__main__":
    main()
