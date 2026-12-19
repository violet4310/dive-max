#!/usr/bin/env python3
"""Run one frozen three-way comparison, one task at a time."""
import argparse
from datetime import datetime
from hashlib import sha256
import json
import os
from pathlib import Path
import re
import runpy
import secrets
from statistics import median

HERE = Path(__file__).resolve().parent
tasks = runpy.run_path(str(HERE / "peer_tasks.py"))
runner = runpy.run_path(str(HERE / "peer_run.py"))
setup = runpy.run_path(str(HERE / "peer_setup.py"))
panel = tasks["panel"]
now, store, encode, digest = [panel[k] for k in ("now", "store", "encode", "digest")]


def require(condition, problem):
    if not condition:
        raise ValueError(problem)


def stamp(value):
    return sha256((encode(value) + "\n").encode()).hexdigest()


def candidate():
    setup["check"]()
    sources = ["compare.py", "tablework.py", "wiki-pool.json", "wiki-reserve.json", "wiki-fresh.json",
               "peers.json", "peer-questions.json", "peer_setup.py", "peer_tasks.py",
               "peer_run.py", "peer_freefall.py", "peer_opensky.cjs", "../Scripts/visual-trial.py"]
    return dict(**panel["fingerprint"](), adapters={f: digest(HERE / f) for f in sources},
                upstream={a: setup["SPEC"][a]["commit"] for a in tasks["agents"] if a != "dive"})


def attempts(jobs):
    for index, task in enumerate(jobs, 1):
        for agent in task["order"]:
            yield index, task, agent


def layout(page):
    if page.mode != "reference":
        return {}
    return dict(tabs=len(page.tabs), options=len(page.options),
                correct=next(i for i, text in enumerate(page.options)
                             if tasks["table"]["normalized"](text) == page.gold))


def run(task, agent, tag):
    page = tasks["workspace"](task)
    initial = stamp(page.visible())
    key = layout(page)
    if agent == "dive":
        raw = panel["transact"](page, True, tag)
        result = raw["result"]
        if result:
            require(result["model"] == runner["MODEL"], "Unexpected model switch")
        record = dict(reason=raw["issue"] or ("verified" if result.get("verified") else "unverified"),
                      first=result.get("first", -1), elapsed=result.get("elapsed", -1),
                      actions=page.actions, objective=page.objective(), approvals=result.get("approvals"),
                      replans=result.get("replans"))
    else:
        record = runner["peer_run"](agent, page, live=True)
    # No prose, HTML, audio, pixels, input text or API replies in the report.
    return dict(agent=agent, initial=initial, layout=key, **record, at=now())


def replay(task, record, source):
    actions, key = record["actions"], record["layout"]
    require(len(actions) <= 18, "Too many clicks")
    for i, event in enumerate(actions):
        require(event == dict(row=event["row"], text="", op="click", revision=i)
                and type(event["row"]) is int and event["row"] >= 0, "Invalid click")
    if task["kind"] != "reference" or source:
        page = tasks["workspace"](task)
        require(key == layout(page) and record["initial"] == stamp(page.visible()), "Changed board or key")
        for event in actions:
            page.respond(event)
        return page.objective()
    # The offline replay only needs row positions. Recomputing the key
    # from the original table and answer file is a separate, optional audit.
    tabs, count, goal = key["tabs"], key["options"], key["correct"]
    expected = 1 + (tasks["table"]["TABLES"][task["table"]]["rows"] + 5) // 6
    require(tabs == expected and 2 <= count <= 5 and 0 <= goal < count, "Invalid answer layout")
    selected, saved, answer = [], False, False
    for event in actions:
        row = event["row"]
        require(not saved, "Click after submission")
        if row < tabs:
            answer = row == tabs - 1
        else:
            require(answer and row <= tabs + count, "Option unavailable")
            if row == tabs + count:
                require(selected, "Save unavailable")
                saved = True
            else:
                selected.append(row - tabs)
    return saved and selected == [goal]


def verify(report, source=False):
    lock, jobs, records = (report[k] for k in ("lock", "tasks", "records"))
    require(report["commit"] == dict(lock=stamp(lock), tasks=stamp(jobs)), "Commitment mismatch")
    require(lock["candidate"]["model"] == runner["MODEL"], "Model mismatch")
    require(jobs == tasks["sample"](int(lock["seed"]), lock.get("excluded", [])), "Shuffle mismatch")
    require(0 <= len(records) <= len(jobs) * 3, "Extra trial")
    previous = datetime.fromisoformat(lock["at"])
    paired, screens = {}, {}
    for (index, task, agent), r in zip(attempts(jobs), records):
        require((index, agent) == (r["index"], r["agent"]), "Trial order changed")
        started, ended = (datetime.fromisoformat(r[k]) for k in ("start", "at"))
        require(previous <= started <= ended, "Clock mismatch")
        previous = ended
        require(-1 <= r["first"] <= r["elapsed"] and bool(r["actions"]) == (r["first"] >= 0), "Timing mismatch")
        board = r["initial"], r["layout"]
        require(screens.setdefault(index, board) == board, "Different initial inputs")
        if agent != "dive":
            require(len(r["frames"]) == len(r["actions"]) + 1, "Missing observation")
            prefix = (index,)
            for i, frame in enumerate(r["frames"]):
                require(screens.setdefault(prefix, frame) == frame, "Frame mismatch on identical path")
                if i < len(r["actions"]):
                    prefix += (r["actions"][i]["row"],)
        elif r["approvals"] is not None:
            require(len(r["actions"]) <= r["approvals"], "Missing approval")
        require(replay(task, r, source) == r["objective"], "Independent outcome mismatch")
        paired.setdefault(index, {})[agent] = r
    return paired


def metrics(paired):
    common = [g for g in paired.values() if len(g) == 3 and all(r["objective"] for r in g.values())]
    for agent in tasks["agents"]:
        rows = [g[agent] for g in paired.values() if agent in g]
        values = {}
        for key in ("first", "elapsed"):
            for name, group in (("all", rows), ("shared", [g[agent] for g in common])):
                times = [r[key] for r in group if r[key] >= 0]
                values[name + "_" + key] = [median(times) if times else None, len(times)]
        print(agent, sum(r["objective"] for r in rows), "/", len(rows), values)


def main():
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("name")
    mode = cli.add_mutually_exclusive_group(required=True)
    mode.add_argument("--freeze", action="store_true")
    mode.add_argument("--next", action="store_true")
    mode.add_argument("--report", action="store_true")
    mode.add_argument("--audit-source", action="store_true")
    cli.add_argument("--exclude", type=Path, help="Exclude all tables in a previous report at freeze time")
    args = cli.parse_args()
    if args.exclude and not args.freeze:
        cli.error("Use --exclude with --freeze")
    if args.audit_source:
        metrics(verify(json.loads(Path(args.name).read_text()), source=True))
        return
    if not re.fullmatch("[a-z0-9-]{1,24}", args.name):
        cli.error("Use lower-case letters, digits and hyphens")
    os.environ["DIVE_CLOUD_MODEL"] = runner["MODEL"]
    folder = HERE.parent / ".build" / ("comparison-" + args.name)
    if args.freeze:
        previous = {}
        if args.exclude:
            reference = json.loads(args.exclude.read_text())
            paired = verify(reference)
            require(len(paired) == 6 and all(len(group)==3 for group in paired.values()), "Incomplete baseline")
            prior = {t["table"] for t in reference["tasks"] if t["kind"] == "reference"}
            previous = dict(excluded=sorted(prior.union(reference["lock"].get("excluded",[]))),
                            baseline=stamp(reference))
        frozen = candidate()
        folder.mkdir(mode=0o700)
        store(folder / "candidate.json", frozen)
        seed = secrets.randbits(128)
        lock = dict(at=now(), candidate=frozen, seed=str(seed), **previous)
        jobs = tasks["sample"](seed, previous.get("excluded", []))
        store(folder / "lock.json", lock)
        store(folder / "tasks.json", jobs)
        store(folder / "commit.json", dict(tasks=stamp(jobs), lock=stamp(lock)))
        print("Frozen", frozen["binary"], stamp(jobs))
        return
    report = {k: json.loads((folder / (k + ".json")).read_text()) for k in ("commit", "tasks", "lock")}
    report["records"] = [json.loads(p.read_text()) for p in sorted(folder.glob("??.json"))]
    paired = verify(report, source=True)
    if args.report:
        metrics(paired)
        if len(report["records"]) == 3 * len(report["tasks"]) and not (folder / "report.json").exists():
            store(folder / "report.json", report)
        return
    batch = None
    for n, (index, task, agent) in enumerate(attempts(report["tasks"]), 1):
        if n <= len(report["records"]):
            continue
        if batch is not None and index != batch:
            break
        batch = index
        require(candidate() == report["lock"]["candidate"], "Frozen candidate changed")
        start = now()
        spot = folder / f"{n:02d}.json"
        store(spot.with_suffix(".started"), dict(start=start, index=index, agent=agent))
        print("START", index, task["kind"], agent, flush=True)
        r = dict(index=index, start=start, **run(task, agent, f"compare-{args.name}-{n}"))
        store(spot, r)
        report["records"].append(r)
        verify(report, source=True)
        print("END", index, agent, r["objective"], r["reason"], r["first"], r["elapsed"],
              len(r["actions"]), "API errors", r.get("failed", "-"), flush=True)
        if r["elapsed"] < 0 or r.get("failed"):
            break


if __name__ == "__main__":
    main()
