#!/usr/bin/env python3
"""Two unmodified questions and one TodoMVC checklist. Use --inline for a shared window."""
from collections import Counter
import csv
import json
from pathlib import Path
import random
import re
import runpy
import sys
import tempfile

HERE = Path(__file__).resolve().parent
table = runpy.run_path(str(HERE / "tablework.py"))
panel = table["panel"]
workflow = panel["shared"]
inline = globals().get("INLINE",False)
if __name__ == "__main__" and sys.argv[1:2] == ["--inline"]:
    inline = True
    sys.argv.pop(1)
manifest = HERE / ("inline-pool.json" if inline else "reference-pool.json")
metadata = json.loads(manifest.read_text())
assert all(metadata[k] == table["META"][k] for k in ("questions","revision"))
pool = metadata["tables"]
assert set(pool).isdisjoint(table["TABLES"])
if inline:
    assert set(pool).isdisjoint(json.loads((HERE/"reference-pool.json").read_text())["tables"])
table["TABLES"].update(pool)


def fingerprint():
    return dict(**panel["fingerprint"](), references=panel["digest"](Path(__file__)),
                tablework=panel["digest"](HERE/"tablework.py"), pool=panel["digest"](manifest))


def sample(seed, excluded=()):
    rng = random.Random(seed)
    candidates = sorted(set(pool).difference(excluded))
    tasks = []
    for i, name in enumerate(rng.sample(candidates, 6)):
        spec = pool[name]
        pairs = rng.choice(spec["pairs"])
        tasks.append(dict(kind="inline" if inline else "reference", mode="text" if i%2 else "picture", table=name,
                          ids=[q[0] for q in pairs], columns=[q[1] for q in pairs],
                          seed=rng.getrandbits(48), initial=sorted(rng.sample(range(6),2))))
    if excluded:
        tasks[0]["excluded"] = sorted(excluded)
    return tasks


def data(task):
    # The source and question texts come from the pinned upstream material.
    # Only the parent materializes answer keys and maps them to row indices.
    lines, questions, expected = table["source"](task)
    with (table["DATA"] / task["table"]).open(encoding="utf-8-sig", newline="") as f:
        rows = list(csv.reader(f))[1:]
    options = sorted({r[c].strip() for r in rows for c in task["columns"]
                      if re.search(r"[^\W_]",r[c])})
    matched = [x for x in options if table["normalized"](x) in expected.values()]
    assert len(matched) == 2 and len(set(expected.values())) == 2
    rng = random.Random(task["seed"])
    choices = matched + rng.sample([x for x in options if x not in matched],4)
    rng.shuffle(choices)
    assert len(set(choices)) == 6 and not {"All","Active","Completed"}.intersection(choices)
    material = "table in this window" if inline else "attached material"
    goal = (f"Use the {material} to update this checklist. Answer both questions.\n"
            + "\n".join(f"{i}. {q}" for i,q in enumerate(questions,1))
            + "\nCheck exactly the two answer items, uncheck all others and finally show only completed items. "
            "Do not change the text or create or remove items.")
    job = workflow["board"]("reference",choices,[choices[i] for i in task["initial"]],matched,
                            "Completed",goal,pixels=task["mode"]=="picture")
    if inline:
        job["trial"]["initial"]["sheet"] = lines
    else:
        job["trial"]["reference"] = lines
    return job, sorted(choices.index(x) for x in matched)


def compress(result, task, job, key, issue):
    # A public receipt contains row positions, never the underlying article
    # or any free-form text from the question or model.
    choices = job["trial"]["initial"]["rows"]
    def row(s):
        return choices.index(s) if s in choices else s if s in ("Completed","All","Active") else "other"
    state = result.get("state",{})
    out = {k:result.get(k) for k in ("referenceRows","firstActionMS","elapsedMS","steps","verified",
                                    "approvals","rememberedTurns","replans","model","pixels","corrected")}
    out.update(moves=[row(x) for x in result.get("sequence",[])],
               rows=[[row(k),v] for k,v in state.get("rows",[])], shown=[row(x) for x in state.get("shown",[])],
               filter=state.get("filter"), key=key, issue=issue, at=panel["now"]())
    if inline:
        out.update(events=[row(x) for x in state.get("events",[])], visibleRows=result.get("visibleRows"))
    out["grade"] = grade(task,out)
    independent = workflow["grade"](job,result)
    assert independent["objective"] == out["grade"]["objective"]
    assert not out["grade"]["passed"] or independent["passed"]
    return out


def grade(task, r):
    end, moves = r["key"], r["moves"]
    assert end == sorted(set(end)) and len(end)==2 and all(0<=x<6 for x in end)
    reached = (r["filter"]=="Completed" and r["rows"]==[[i,i in end] for i in range(6)] and
               r["shown"]==end and r["corrected"] is False)
    clean = (moves[-1:]==["Completed"] and r["steps"]==len(moves)==r["approvals"] and
             Counter(moves[:-1])==Counter(set(task["initial"])^set(end)))
    count = pool[task["table"]]["rows"]+1
    if inline:
        # The filter recorded by JS is read before the grader changes view.
        # A transient extra action fails even if it was undone.
        clean = clean and r["events"] == moves
        linked = r["referenceRows"] == 0 and r["visibleRows"] == count
    else:
        linked = r["referenceRows"] == count and r["rememberedTurns"] == 0
    linked = linked and r["pixels"] == (task["mode"]=="picture")
    return dict(objective=reached, minimal=clean, reference=linked, falseSuccess=not reached and r["verified"] is True,
                passed=bool(reached and clean and linked and r["verified"] is True and not r["issue"]))


def run(task, cloud, tag):
    assert cloud
    job,key = data(task)
    with tempfile.TemporaryDirectory(dir=HERE.parent/".build", prefix=tag+"-") as temp:
        path=Path(temp)
        workflow["run"](path,1,job)
        receipt=json.loads((path/"01.json").read_text())
        try:
            r=compress(receipt["result"],task,job,key,receipt["issue"])
        except Exception:
            # A scoring error must never force a fresh model attempt.
            # Preserve this synthetic run outside the temporary directory.
            panel["store"](path.with_name(path.name+"-ungraded.json"),receipt)
            raise
        # Keep the conventional timings for the existing small-batch driver.
        r["result"]=dict(first=r["firstActionMS"],elapsed=r["elapsedMS"],steps=r["steps"],
                         status="verified" if r["verified"] else "unverified")
        return r


def verify(bundle, source=False):
    jobs = bundle["tasks"]
    assert bundle["lock"]["candidate"]["pool"] == panel["digest"](manifest)
    assert jobs == sample(int(bundle["lock"]["seed"]),jobs[0].get("excluded",()))
    assert len(bundle["attempts"])<=len(jobs)
    for task,r in zip(jobs,bundle["attempts"]):
        # An interrupted scorer may leave only a launch record and a
        # console timing. No DOM proof means no score or success credit.
        if r.get("issue")=="missing-dom":
            assert r["grade"]=={"unscorable":True} and "rows" not in r
            continue
        assert r["grade"]==grade(task,r)
        if source:
            assert r["key"]==data(task)[1]
        if not r["issue"]:
            assert r["grade"]["reference"]
            assert -1<=r["firstActionMS"]<=r["elapsedMS"]
    counts=Counter(k for r in bundle["attempts"] for k,v in r["grade"].items() if v)
    print(len(bundle["attempts"]),"of",len(jobs),dict(counts))


def smoke():
    groups=sample(2016)
    second=sample(317,[job["table"] for job in groups])
    assert len({t["table"] for t in groups+second})==12
    for task in groups+second:
        key=[0,3]
        moves=sorted(set(task["initial"])^set(key))+["Completed"]
        r=dict(key=key,referenceRows=pool[task["table"]]["rows"]+1,moves=moves,corrected=False,
               filter="Completed",rows=[[i,i in key] for i in range(6)],shown=key,issue="",verified=True,
               approvals=len(moves),steps=len(moves),rememberedTurns=0,pixels=task["mode"]=="picture")
        if inline:
            r.update(events=moves,visibleRows=r["referenceRows"],referenceRows=0)
            bad=[dict(events=[0,0]+moves),dict(visibleRows=0),dict(referenceRows=3)]
        else:
            bad=[dict(rememberedTurns=1),dict(referenceRows=0)]
        assert grade(task,r)["passed"]
        for mutation in bad+[dict(moves=[0,0]+moves),dict(filter="All"),dict(shown=[0]),dict(verified=False)]:
            assert not grade(task,dict(r,**mutation))["passed"]
    print("PASS", "inline" if inline else "cross-window", "grading without inspecting any held-out question")


if __name__ == "__main__":
    if sys.argv[1:]==["--prepare"]:
        table["prepare"]()
    elif len(sys.argv)==3 and sys.argv[1]=="--audit-source":
        verify(json.loads(Path(sys.argv[2]).read_text()),source=True)
    else:
        excluded = []
        if len(sys.argv)==5 and sys.argv[2:4]==["--freeze","--exclude"]:
            baseline=json.loads(Path(sys.argv[4]).read_text())
            verify(baseline)
            excluded=[job["table"] for job in baseline["tasks"]]
            sys.argv=sys.argv[:3]
        if "--batch" in sys.argv:
            workflow["preflight"](dict(pixels=True))
        panel["campaign"]("inline" if inline else "references", __doc__, fingerprint, lambda seed:sample(seed,excluded),run,verify,smoke)
