#!/usr/bin/env python3
"""Paired switch-planning regression with a native in-memory panel. No desktop."""
import argparse
from collections import Counter
import json
import os
from pathlib import Path
import runpy
import secrets
import statistics

HERE = Path(__file__).resolve().parent
p = runpy.run_path(str(HERE/"panels.py"))
w = p["shared"]
VIEWS = ("All","Active","Completed")


def tasks(seed):
    # Use only uncorrected list tasks. The first action is timed after
    # a fresh observation. Each process sees the very same initial panel.
    return [t for t in w["lists"](seed) if "correction" not in t["trial"]]


class Panel(p["Workspace"]):
    def __init__(self, task):
        super().__init__(0,"controls")
        initial = task["trial"]["initial"]
        self.names = initial["rows"]
        self.active = {self.names[i] for i in initial["completed"]}
        self.view = "All"
        self.goal = task["trial"]["goal"]
        self.pixels = task["pixels"]
        self.moves = []

    def render(self):
        shown = [x for x in self.names if self.view == "All" or ((x in self.active) == (self.view=="Completed"))]
        return [p["toggle"](x,x in self.active) for x in shown]+[p["button"](x,x==self.view) for x in VIEWS]

    def apply(self,key,text):
        assert not text
        self.moves.append(key)
        if key in VIEWS:
            self.view = key
        else:
            assert key in self.names
            self.active.symmetric_difference_update({key})


def grade(task,r):
    board = Panel(task)
    start = board.active.copy()
    for i,m in enumerate(r["moves"]):
        rows = board.render()
        row = next(j for j,node in enumerate(rows) if node["title"]==m)
        board.respond(dict(revision=i,op="click",row=row,text=""))
    goal = set(task["oracle"]["final"])
    view = task["oracle"]["view"]
    actual = board.view==view and board.active==goal
    clicks = r["moves"]
    if view!="All":
        clean = clicks[-1:] == [view] and Counter(clicks[:-1])==Counter(start ^ goal)
    else:
        clean = Counter(clicks)==Counter(start ^ goal)
    clean = clean and r["steps"]==len(clicks)==r["approvals"]
    return dict(objective=actual,minimal=clean,falseSuccess=r["verified"] and not actual,
                passed=actual and clean and r["verified"] and not r["issue"])


def verify(bundle):
    batch = tasks(bundle["seed"])
    assert len(batch)==4 and len(bundle["attempts"])<=8
    def order(i):
        return ["before","after"] if i in (0,3) else ["after","before"]
    pairs = []
    for i,task in enumerate(batch):
        group=bundle["attempts"][2*i:2*i+2]
        for r,version in zip(group,order(i)):
            assert r["version"]==version and r["task"]==task["id"]
            assert grade(task,r)==r["grade"]
            if not r["issue"]:
                assert r["model"]==bundle["model"] and -1<=r["first"]<=r["elapsed"]
        if len(group)==2 and all(r["grade"]["passed"] for r in group):
            pairs.append({r["version"]:r for r in group})
    for name in ("before","after"):
        passed=sum(r["grade"]["passed"] for r in bundle["attempts"] if r["version"]==name)
        timing={k:statistics.median(pair[name][k] for pair in pairs) for k in ("first","elapsed")} if pairs else {}
        print(name,"passes",passed,"both",len(pairs),timing)


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory",type=Path)
    parser.add_argument("--before",type=Path)
    parser.add_argument("--freeze",action="store_true")
    parser.add_argument("--pair",action="store_true",help="two paid API trials")
    args=parser.parse_args()
    root=args.directory
    lock=root/"schedule.json"
    versions={"before":args.before,"after":p["BINARY"]}
    def pins():
        return {k:p["digest"](v) for k,v in versions.items()}
    if args.freeze:
        assert not args.pair and args.before
        root.mkdir(mode=0o700)
        snapshot=pins()
        p["store"](lock,dict(versions=snapshot,seed=secrets.randbits(62),model="ali/qwen4-max",
                             harness=p["digest"](Path(__file__)),at=p["now"]()))
        return
    bundle=json.loads(lock.read_text())
    paths=sorted(root.glob("??.json"))
    bundle["attempts"]=[json.loads(x.read_text()) for x in paths]
    verify(bundle)
    if not args.pair:
        if len(paths)==8 and not (root/"report.json").exists():
            p["store"](root/"report.json",bundle)
        return
    assert args.before and bundle["versions"]==pins() and bundle["harness"]==p["digest"](Path(__file__))
    os.environ["DIVE_CLOUD_MODEL"]=bundle["model"]
    assert len(paths)%2==0 and len(paths)<8
    i=len(paths)//2
    task=tasks(bundle["seed"])[i]
    for n,version in enumerate((["before","after"] if i in (0,3) else ["after","before"]),len(paths)+1):
        p["store"](root/f"{n:02d}.started",dict(at=p["now"](),task=task["id"],version=version))
        board=Panel(task)
        rec=p["transact"](board,True,"dive-pair",binary=versions[version].resolve())
        result=rec["result"]
        out={k:result.get(k) for k in ("steps","first","elapsed","model","approvals","replans")}
        out.update(verified=result.get("verified") is True,version=version,task=task["id"],
                   moves=board.moves,issue=rec["issue"],at=rec["at"])
        out["grade"]=grade(task,out)
        p["store"](root/f"{n:02d}.json",out)
        print(task["id"],version,out["grade"],out["first"],out["elapsed"],flush=True)


if __name__=="__main__":
    main()
