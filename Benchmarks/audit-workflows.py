#!/usr/bin/env python3
"""Regrade immutable synthetic receipts. No app, network, raw AV, or credentials."""
from datetime import datetime
from hashlib import sha256
import json
from pathlib import Path
import runpy
import statistics

ROOT = Path(__file__).resolve().parents[1]
DATA = ROOT / "Research/measurements/agent-012"
suite = runpy.run_path(str(ROOT / "Scripts/workflow-blind.py"))


def digest(obj):
    # The one trailing LF is part of the original commitment.
    return sha256((suite["encode"](obj) + "\n").encode()).hexdigest()


def check(ok, message):
    if not ok:
        raise ValueError(message)


def regrade(name, bundle):
    packet, lock, receipts = bundle["packet"], bundle["lock"], bundle["receipts"]
    check(bundle["commitment"] == dict(lock=digest(lock), packet=digest(packet)), name + ": altered trial list")
    generate = suite["SUITES"][lock.get("suite","mixed")]
    tasks = packet["tasks"]
    check(generate(int(packet["seed"])) == tasks, name + ": seed mismatch")
    check(len(receipts) <= len(tasks), name + ": extra trial")
    previous = datetime.fromisoformat(lock["at"])
    totals = []
    for i, ((start, receipt), task) in enumerate(zip(receipts, tasks), 1):
        tag = f"{name} #{i}"
        check(start["id"] == task["id"] == receipt["id"], tag + ": order changed")
        begin, end = datetime.fromisoformat(start["at"]), datetime.fromisoformat(receipt["at"])
        check(previous <= begin <= end, tag + ": invalid clocks")
        previous = end
        result = receipt["result"]
        check(bool(result) != bool(receipt["issue"]), tag + ": missing outcome")
        if result:
            check(result["pixels"] == task["pixels"], tag + ": wrong modality")
            areas = lock.get("visualAreas", False) and "oracle" not in task and task["pixels"]
            check(result.get("visualAreas", False) is areas, tag + ": visual selection setting changed")
            check(0 <= result["elapsedMS"] <= receipt["wallMS"] + 50, tag + ": timing")
            check(-1 <= result["firstActionMS"] <= result["elapsedMS"], tag + ": dispatch")
            if task.get("spoken"):
                check(result["voice"].get("dualASR", False) == lock.get("dualASR", False), tag + ": ASR mode changed")
                check(not result["voice"].get("injected", False), tag + ": injected transcript in scored run")
                heard = result["voice"]["transcripts"]
                restored = result["voice"].get("asrRecovery", [])
                check(not restored or lock.get("dualASR", False) and
                      all(1 <= i <= len(heard) for i in restored), tag + ": invalid ASR recovery")
                check(result["instruction"] == (heard[0] if heard else ""), tag + ": wrong transcript")
                check(result["voice"]["dispatch"][:1] == ([result["firstActionMS"]] if result["steps"] else []),
                      tag + ": first dispatch")
            elif "oracle" in task:
                check(result["instruction"] == task["trial"]["goal"], tag + ": wrong instruction")
        score = suite["grade"](task, result)
        check(score == receipt["score"], tag + ": wrong grade")
        totals.append((task, receipt))

    def median(key):
        values = [r["result"][key] for _, r in totals if r["result"].get(key, -1) >= 0]
        return f"{statistics.median(values)} ms (n={len(values)})" if values else "n/a"

    fields = ["objective", "passed", "falseSuccess"]
    scores = {k: sum(r["score"][k] for _, r in totals) for k in fields}
    failed = [t["id"] for t, r in totals if not r["score"]["passed"]]
    print(name, f"{len(receipts)}/{len(tasks)} started", scores,
          "infrastructure", sum(bool(r["issue"]) for _, r in totals))
    print(" dispatch", median("firstActionMS"), "finish", median("elapsedMS"), "misses", failed)
    return totals


def voice(records):
    pairs = records["preparation"]
    check([r["label"] for r in pairs] == ["1w", "1c", "2c", "2w", "3w", "3c"], "order")
    for r in pairs:
        check(r["passed"] and r["steps"] == 1 and r["feedback"] == 1 and r["frames"] >= 2, "task outcome")
        check(0 <= r["action"] <= r["verification"] and r["down"] >= r["admitted"] > 0, "timing")
        check(r["label"].endswith("w") or r["overlap"] == 0, "cold preparation")
    for suffix in "wc":
        data = [r for r in pairs if r["label"].endswith(suffix)]
        print("prepared" if suffix == "w" else "ordinary", len(data),
              "clip end to dispatch", statistics.median(r["asr"] + r["action"] for r in data),
              "clip end to verified", statistics.median(r["asr"] + r["verification"] for r in data))
    for r in records["history"]:
        check((r["places"][0] == r["observed"] and r["steps"] == 1 and r["verified"]) == r["passed"],
              "incorrect history outcome")
    print("history development", [r["passed"] for r in records["history"]])
    interruption = records["interruption"]
    check(interruption["passed"] and interruption["takeover"] > 0 and interruption["steps"] == 1,
          "missing interruption")
    print("interruption", interruption["takeover"], "ms")


def audio_end():
    source = json.loads((DATA / "audio-end.json").read_text())
    rows = source["trials"]
    order = "".join(item["mode"] + "\n" for item in rows)
    check(sha256(order.encode()).hexdigest() == source["fingerprint"]["order"], "audio order changed")
    check(len(rows) == 6 and all({a["mode"], b["mode"]} == {"manual", "auto"}
          for a, b in zip(rows[::2], rows[1::2])), "missing endpoint pair")
    for i, r in enumerate(rows, 1):
        check(r["index"] == i and r["commits"] == (2 if r["mode"] == "manual" else 0), "unexpected end count")
        ok = (r["active"] and r["turnCount"] == 2 and r["stepsBeforeCorrection"] == 1
              and r["keys"] == ["click 海岸", "click 星光"] and r["status"]
              and r["feedback"] == 1 and r["audio"] >= 6000 and r["frames"] >= 3
              and 0 < r["action"] <= r["elapsed"] and min(r["firstASR"], r["asr"], r["cancel"]) > 0)
        check(ok == r["passed"], "incorrect end of speech verdict")
    for mode in ("manual", "auto"):
        passed = [r for r in rows if r["mode"] == mode and r["passed"]]
        def measured(r, key):
            return r[key] + (r["asr"] if key in ("action", "elapsed") else 0)
        print("speech end", mode, len(passed), {k: statistics.median(measured(r,k) for r in passed)
              for k in ("cancel", "asr", "action", "elapsed")} if passed else {})


def recovery():
    # Development-only replay. It cannot contribute a new blind result.
    report = json.loads((DATA / "transcript-recovery.json").read_text(encoding="utf-8"))
    check(report["development"] and report["initialError"]["score"]["falseSuccess"], "lost initial failure")
    source = json.loads((DATA / ("run-" + report["case"] + ".json")).read_text(encoding="utf-8"))
    task = source["packet"]["tasks"][report["index"] - 1]
    check(task["spoken"] and report["timeoutMS"] > 0, "missing replay source or timeout")
    for sample in report["speechOnly"]:
        check(sample["audioMS"] == sample["receivedMS"] and sample["tailMS"] > 0, "missing speech spans")
    for run in report["tests"]:
        receipt = run["receipt"]
        v = receipt["voice"]
        check(suite["grade"](task, receipt) == run["score"], "incorrect development grade")
        if run["cut"]:
            check(run["trace"] and all(short == 2 and peak >= 8 for short, peak, _ in run["trace"]),
                  "fault did not cover a substantial transcript")
            check(len(run["checks"]) == len(v["asrRecovery"]), "unpaired transcripts")
            for (size, duration), index in zip(run["checks"], v["asrRecovery"]):
                check(abs(duration - run["trace"][index-1][2] / 32) <= 300
                      and size == len(v["transcripts"][index-1]), "incomplete alternate recovery")
    print("transcript development", [(t["test"], t["score"]["passed"]) for t in report["tests"]])



def timed_pictures():
    bundle=json.loads((DATA / "timed-pictures.json").read_text())
    check(bundle["development"] and len(bundle["attempts"])==3,"timed picture protocol")
    places=["雪山","海岸","沙丘"]
    elapsed=[]
    for i,r in enumerate(bundle["attempts"]):
        check(r["rotation"]==i and r["story"]==places[i:]+places[:i],"rotated images")
        sent=r["sent"]
        check(sent==sorted(set(sent)) and len(sent)==r["uplink"]==7 and
              sent[2]<r["onset"]<sent[3] and r["viewsAtRequest"]==6,"picture timing")
        if r["indexed"]=="seconds":
            check("两秒前" in r["transcript"],"time command")
            ref=sum(t<=r["onset"]-2000 for t in sent)
        else:
            check(r["indexed"]=="number" and "第二帧" in r["transcript"],"frame command")
            ref=2
        check(1<=ref<=3 and r["reference"]==ref and r["history"]==1,"single requested frame")
        check(abs(r["msBefore"]+sent[ref-1]-r["onset"])<=60,"independent frame time")
        check(r["result"]==r["target"]==r["story"][ref-1] and r["preserved"] and r["verified"]
            and r["steps"]==r["feedback"]==1 and r["down"]>=6400,"temporal selection")
        check(0<r["firstAction"]<=r["elapsed"] and r["ASR"]>=0,"temporal clock")
        elapsed.append(r["ASR"]+r["elapsed"])
    print("timed pictures, audio tail to verified (ms)",elapsed)


if __name__ == "__main__":
    timed_pictures()
    files = sorted(DATA.glob("run-*.json"))
    check(len(files) >= 2, "missing campaigns")
    for file in files:
        regrade(file.stem, json.loads(file.read_text(encoding="utf-8")))
    panels = runpy.run_path(str(ROOT/"Benchmarks/panels.py"))
    for file in sorted(DATA.glob("panels-*.json")):
        bundle = json.loads(file.read_text(encoding="utf-8"))
        check(bundle["commit"] == {k: digest(bundle[k]) for k in ("tasks","lock")}, "changed panel seed")
        print(file.stem,end=" ")
        panels["verify"](bundle)
    tablework = runpy.run_path(str(ROOT / "Benchmarks/tablework.py"))
    table_history = set()
    for file in sorted(DATA.glob("tables-*.json")):
        bundle = json.loads(file.read_text(encoding="utf-8"))
        check(bundle["commit"] == {k: digest(bundle[k]) for k in ("tasks","lock")}, "changed report seed")
        print(file.stem,end=" ")
        tablework["verify"](bundle, compare_source=False)
        names = {t["table"] for t in bundle["tasks"]}
        check(table_history.isdisjoint(names), "reused report source table")
        table_history.update(names)
    comparison = runpy.run_path(str(ROOT / "Benchmarks/compare.py"))
    check(table_history.isdisjoint(comparison["tasks"]["pool"]), "contaminated comparison pool")
    prior_comparisons = {}
    for file in sorted(DATA.glob("comparison-*.json")):
        bundle = json.loads(file.read_text(encoding="utf-8"))
        paired = comparison["verify"](bundle)
        reference_tables = {t["table"] for t in bundle["tasks"] if t["kind"] == "reference"}
        check(len(reference_tables)==4 and table_history.isdisjoint(reference_tables), "repeated comparison table")
        table_history.update(reference_tables)
        lock = bundle["lock"]
        excluded = set(lock.get("excluded", []))
        if excluded:
            check(prior_comparisons.get(lock["baseline"]) == excluded, "wrong prior table exclusion")
        prior_comparisons[digest(bundle)] = reference_tables | excluded
        check(len(paired) == 6 and all(len(group) == 3 for group in paired.values()), "missing paired trial")
        print(file.stem)
        comparison["metrics"](paired)
    for kind in ("references","inline"):
        references = runpy.run_path(str(ROOT / "Benchmarks/references.py"),init_globals={"INLINE":kind=="inline"})
        for file in sorted(DATA.glob(f"{kind}-*.json")):
            bundle=json.loads(file.read_text(encoding="utf-8"))
            check(bundle["commit"] == {k:digest(bundle[k]) for k in ("tasks","lock")}, "changed reference tasks")
            sources={task["table"] for task in bundle["tasks"]}
            check(len(sources)==6 and sources.isdisjoint(table_history),"repeated source table")
            table_history.update(sources)
            print(file.stem,end=" ")
            references["verify"](bundle)
    desk = runpy.run_path(str(ROOT / "Benchmarks/desk_pair.py"))
    for file in sorted(DATA.glob("desk-*.json")):
        bundle = json.loads(file.read_text(encoding="utf-8"))
        desk["verify"](bundle)
        names = {t["table"] for t in bundle["tasks"]}
        check(len(names) == 3 and names.isdisjoint(table_history), "repeated desk sources")
        table_history.update(names)
        check("own" in bundle["records"], "missing desk data")
        for side, entries in bundle["records"].items():
            counts = [sum(x["grade"][metric] for x in entries) for metric in ("objective", "minimal", "passed")]
            print(file.stem, side, "objective, minimal, both", counts)
    webpage = runpy.run_path(str(ROOT/"Benchmarks/web_compare.py"))
    seeds=set()
    for file in sorted(DATA.glob("web-*.json")):
        bundle=json.loads(file.read_text(encoding="utf-8"))
        print(file.stem)
        check(len(bundle["records"])==18,"Incomplete web campaign")
        for task in bundle["tasks"]:
            check((task["name"],task["seed"]) not in seeds,"Reused web seed")
            seeds.add((task["name"],task["seed"]))
        webpage["verify"](bundle)
    planning = runpy.run_path(str(ROOT / "Benchmarks/plans.py"))
    planning["verify"](json.loads((DATA / "plans-ah.json").read_text(encoding="utf-8")))
    speaker = runpy.run_path(str(ROOT / "Benchmarks/speech-profile.py"))
    speaker["audit"](json.loads((DATA / "speech-forecast.json").read_text(encoding="utf-8")))
    voice(json.loads((DATA / "duplex.json").read_text(encoding="utf-8")))
    records = json.loads((DATA / "midturn.json").read_text(encoding="utf-8"))
    for i, record in enumerate(records, 1):
        check(record["index"] == i and record["afterStep"] == 1 and record["takeover"] > 0,
              "missing in-progress interruption")
        check(record["firstAction"] >= 0 and record["down"] >= record["admitted"] > 6000,
              "missing first dispatch or cloud reply")
        check(record["applied"][:1] == ["click 海岸"] and record["feedback"] == 1, "first change or feedback")
        ok = (record["applied"] == ["click 海岸", "click 星光"] and record["verified"]
              and record["frames"] >= 3 and record["verification"] is not None
              and 0 <= record["action"] <= record["verification"])
        check(ok == record["passed"], "incorrect mid-turn outcome")
    print("mid-turn development", [(r["takeover"], r["passed"]) for r in records])
    samples = json.loads((DATA / "onset.json").read_text(encoding="utf-8"))
    for i, r in enumerate(samples, 1):
        check(r["index"] == i and r["changes"] in [1,4] and len(set(r["order"])) == 3, "missing speech sequence")
        check(-1 <= r["firstAction"] <= r["elapsed"] and r["elapsed"] >= 0, "unexpected speech timing")
        expected = 2 + r["changes"]
        ok = (r["verified"] and r["steps"] == 1 and r["order"][1] == r["observed"] and r["titleRetained"]
              and r["anchor"] == (2 if r["changes"] == 1 else 1) and r["history"] == 3
              and r["viewsAtRequest"] == expected and r["uplink"] > expected and r["feedback"] == 1
              and r["down"] >= 6400)
        check(ok == r["passed"], "incorrect speech reference outcome")
    print("at speech onset", [(r["index"],r["passed"],r["elapsed"] + r["ASR"]) for r in samples])
    dialogues = json.loads((DATA / "dialogue.json").read_text(encoding="utf-8"))
    for i, r in enumerate(dialogues, 1):
        check(r["index"] == i and len(r["tokens"]) == 2 and r["tokens"][0] < r["tokens"][1],
              "missing dialogue or wrong generation order")
        check(r["expected"] in {"海岸", "沙丘"} and not r["secondNamesGoal"] and r["frames"] >= 2,
              "missing cross-turn reference")
        check(r["down"] >= r["admitted"] >= 6000 and 0 <= r["action"] <= r["elapsed"], "reply or action missing")
        ok = (r["mentioned"] == [r["expected"]] and r["observed"] == r["expected"] and r["verified"]
              and r["actions"] == ["click " + r["expected"]] and r["feedback"] == 1)
        # The initial driver used recognition generation 2 as the second
        # utterance. Retain its failed verdict separately from the outcome.
        old_driver_error = r["build"] == "R" and r["tokens"] == [2, 3]
        check(r["passed"] == (ok and not old_driver_error), "incorrect reference outcome")
    print("dialogue", [(r["expected"], r["passed"], r["asr"] + r["elapsed"]) for r in dialogues])
    resumes = json.loads((DATA / "resume.json").read_text(encoding="utf-8"))
    for i, r in enumerate(resumes, 1):
        check(r["index"] == i and r["target"] in {"海岸","沙丘"}, "missing interrupted request")
        pause, final = r["progress"], r["resume"]
        expected = [r["target"], "网格" if r["target"] == "海岸" else "月亮"]
        ok = (r["active"] and r["firstApplied"] == r["paused"] == expected[:1] and r["statusChecked"]
              and pause["cancel"] > 0 and pause["answer"] >= 0 and pause["audio"] > 6400 and pause["feedback"] == 1
              and r["correct"] and r["verified"] and r["applied"] == expected
              and final["undos"] == 2 and final["frames"] >= 3 and final["turns"] == 3 and final["audio"] > 6400
              and final["feedback"] == 2 and 0 <= final["action"] <= final["elapsed"])
        check(ok == r["passed"], "progress and resume outcome")
    print("resume", [(r["target"], r["progress"]["cancel"], r["passed"]) for r in resumes])
    audio_end()
    recovery()
    print("PASS · offline audit")
