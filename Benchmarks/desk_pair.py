#!/usr/bin/env python3
"""One frozen sample, two clients, one offline WebKit evaluator.

The optional --show mode only presents the task. An operator controls the
other assistant and must confirm the end of screen sharing before 'close'.
"""
import argparse
import base64
from collections import Counter
import hashlib
import json
import os
from pathlib import Path
import random
import runpy
import secrets
import subprocess
import time

HERE = Path(__file__).resolve().parent
ROOT = HERE.parent
ARCHIVE = ROOT / "Research/measurements/agent-012"
ref = runpy.run_path(str(HERE / "references.py"), init_globals={"INLINE": True})
flow = ref["workflow"]
binary = flow["BINARY"]
encode, store, now = [flow[k] for k in ("encode", "store", "now")]


def require(condition, message):
    if not condition:
        raise ValueError(message)


def digest(obj):
    return hashlib.sha256((encode(obj) + "\n").encode()).hexdigest()


def candidate():
    return dict(**ref["fingerprint"](), driver=flow["digest"](Path(__file__)))


def history():
    return sorted({task["table"] for file in ARCHIVE.glob("inline-*.json")
                   for task in json.loads(file.read_text())["tasks"]})


def draw(seed, excluded):
    rng = random.Random(seed)
    tables = sorted(set(ref["pool"]).difference(excluded))
    tasks = []
    for name in rng.sample(tables, 3):
        questions = rng.choice(ref["pool"][name]["pairs"])
        tasks.append(dict(kind="inline", mode="picture", table=name, ids=[q[0] for q in questions],
                          columns=[q[1] for q in questions], seed=rng.getrandbits(48),
                          initial=sorted(rng.sample(range(6), 2))))
    return tasks


def material(task):
    job, key = ref["data"](task)
    # A one-line prompt permits identical text in single-line input clients.
    trial = job["trial"]
    trial["goal"] = "  ".join(trial["goal"].splitlines())
    return job, key


def freeze(folder):
    build = candidate()
    excluded = history()
    seed = secrets.randbits(128)
    lock = dict(candidate=build, excluded=excluded, seed=str(seed), at=now())
    tasks = draw(seed, excluded)
    store(folder / "lock.json", dict(lock=lock, tasks=tasks, commitment=digest([lock, tasks])))
    print("Frozen", len(tasks), digest([lock, tasks]))


def grade(task, r):
    # The common score uses only the app's observed clicks and final DOM.
    # A model's self-verification is an additional, separate measurement.
    key = r["key"]
    require(len(key) == 2 and sorted(set(key)) == key and all(type(i) is int and 0 <= i < 6 for i in key),
            "Invalid expected answer indices")
    moves, times = r["events"], r["domClockMS"]
    require(len(moves) == len(times) and times == sorted(times)
            and all(type(x) is int and 0 <= x <= 120000 for x in times), "Invalid event clock")
    end = r["rows"] == [[i, i in key] for i in range(6)] and r["shown"] == key and r["filter"] == "Completed"
    minimal = (moves[-1:] == ["Completed"] and Counter(moves[:-1]) == Counter(set(task["initial"]) ^ set(key)))
    return dict(objective=end, minimal=minimal, passed=bool(end and minimal and not r["issue"]))


def receipt(job, key, task, result, issue):
    trial = job["trial"]
    choices = trial["initial"]["rows"]

    def index(label):
        if label in choices:
            return choices.index(label)
        return label if label in ("All", "Active", "Completed") else "other"

    dom = result.get("state", {})
    events = dom.get("events", [])
    r = dict(key=key, input=digest(trial), issue=issue, at=now(), events=[index(v) for v in events],
             domClockMS=result.get("domClockMS", []), rows=[[index(k), v] for k, v in dom.get("rows", [])],
             shown=[index(v) for v in dom.get("shown", [])], filter=index(dom.get("filter")))
    r["grade"] = grade(task, r)
    independent = flow["grade"](job, dict(sequence=events, state=dom, steps=len(events), corrected=False))
    require(all(r["grade"][k] == independent[k] for k in ("objective", "minimal")), "Grading disagreement")
    return r


def own(job, key, task, tag):
    command = [str(binary), "--workflow-check", "--cloud", "--pixels", "--fixture-clock"]
    result, issue = {}, ""
    try:
        process = subprocess.run(command, cwd=ROOT, text=True, capture_output=True, timeout=145,
                                 input=encode(job["trial"]) + "\n", env=dict(os.environ, CU_EVAL_TASK=tag))
        packets = [line[6:] for line in process.stdout.splitlines() if line.startswith("BOARD ")]
        if not process.returncode and len(packets) == 1:
            result = json.loads(packets[0])
        else:
            issue = "focus" if "前台被切换" in process.stdout + process.stderr else "no-receipt"
    except subprocess.TimeoutExpired:
        issue = "timeout"
    r = receipt(job, key, task, result, issue)
    r.update({k: result.get(k) for k in ("verified", "steps", "replans", "approvals",
                                          "model", "visibleRows", "elapsedMS")})
    r["consistent"] = result.get("sequence") == result.get("state", {}).get("events")
    return r


def show(job, key, task, tag):
    # Present only the pinned table and list. Do not launch, type into,
    # approve actions in or attempt to control a separate assistant here.
    env = {k: v for k, v in os.environ.items() if k in ("PATH", "LANG", "HOME", "TMPDIR")}
    env.update(CU_EVAL_TASK=tag, DIVE_EVAL_BOARD=base64.b64encode(
        encode(job["trial"]["initial"]).encode()).decode())
    board = subprocess.Popen([str(binary), "--present-board"], cwd=ROOT, env=env, start_new_session=True,
                             stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)
    require(board.stdout.readline().strip() == "READY", "Presentation unavailable")
    print("READY", job["trial"]["goal"], flush=True)
    print("Send 'start' on submit, 'score' after completion, 'close' only after sharing ends.", flush=True)
    require(input() == "start", "Quit the board manually after ending screen sharing")
    origin = time.time_ns() // 1_000_000
    require(input() == "score", "End session before closing the board")
    elapsed = time.time_ns() // 1_000_000 - origin
    board.stdin.write("score\n")
    board.stdin.flush()
    message = board.stdout.readline()
    print("SCORED. End the shared session before typing 'close'.", flush=True)
    require(input() == "close", "Close the board manually after ending screen sharing")
    board.stdin.write("close\n")
    board.stdin.flush()
    require(board.wait(timeout=5) == 0, "Board exited unexpectedly")
    dom = json.loads(message)
    offsets = [at - origin for at in dom.pop("times")]
    invalid = any(x < 0 or x > 120000 for x in offsets) or elapsed > 120000
    return receipt(job, key, task, {} if invalid else dict(state=dom, domClockMS=offsets),
                   "outside-window" if invalid else "")


def verify(bundle, source=False):
    tasks, lock = bundle["tasks"], bundle["lock"]
    require(lock["excluded"] == history(), "Incomplete source exclusions")
    require(tasks == draw(int(lock["seed"]), lock["excluded"]), "Sample mismatch")
    require(bundle["commitment"] == digest([lock, tasks]), "Changed commitment")
    require(lock["candidate"]["pool"] == flow["digest"](ref["manifest"]), "Changed table pool")
    records = bundle.get("records", {})
    for side, receipts in records.items():
        require(side in ("own", "external") and len(receipts) == 3, "Incomplete series")
        for task, r in zip(tasks, receipts):
            require(grade(task, r) == r["grade"], "Incorrect score")
            if source:
                job, key = material(task)
                require(key == r["key"] and digest(job["trial"]) == r["input"], "Changed source or answers")
    if len(records) == 2:
        for a, b in zip(records["own"], records["external"]):
            require(a["key"] == b["key"] and a["input"] == b["input"], "Different tasks")


def run():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("folder", type=Path)
    op = parser.add_mutually_exclusive_group(required=True)
    op.add_argument("--freeze", action="store_true")
    op.add_argument("--own", type=int, choices=(1, 2, 3))
    op.add_argument("--show", type=int, choices=(1, 2, 3))
    op.add_argument("--export", type=Path)
    opts = parser.parse_args()
    folder = opts.folder
    if opts.freeze:
        folder.mkdir(parents=True, exist_ok=False)
        return freeze(folder)
    bundle = json.loads((folder / "lock.json").read_text())
    verify(bundle)
    if opts.export:
        records = bundle["records"] = {}
        for side in ("own", "external"):
            paths = [folder / f"{side}-{i}.json" for i in range(1, 4)]
            if not any(folder.glob(side + "-*.started")):
                continue
            records[side] = [json.loads(p.read_text()) for p in paths]
        require(records, "No completed series")
        verify(bundle, source=True)
        store(opts.export, bundle)
        return
    require(candidate() == bundle["lock"]["candidate"], "Build or driver changed after freeze")
    index = opts.own or opts.show
    side = "own" if opts.own else "external"
    task = bundle["tasks"][index-1]
    job, key = material(task)
    flow["preflight"](job)
    tag = f"desk-pair-{side}-{index}"
    store(folder / f"{side}-{index}.started", dict(at=now(), input=digest(job["trial"])))
    r = (own if opts.own else show)(job, key, task, tag)
    store(folder / f"{side}-{index}.json", r)
    print(side, index, r["grade"], "verified", r.get("verified"), r["domClockMS"], r["issue"])


if __name__ == "__main__":
    run()
