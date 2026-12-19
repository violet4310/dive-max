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
                check(result["voice"].get("captureQueue", False) is task.get("captureQueue", False),
                      tag + ": microphone queue changed")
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


def frame_pairs():
    study = json.loads((DATA/"frame-pairs.json").read_text())
    rows = study["attempts"]
    modes=["number","seconds","pictures","seconds","number"]
    check(study["development"] and [r["mode"] for r in rows] == modes,"Picture pairs lost a trial")
    for index,r in enumerate(rows):
        sent = r["sent"]
        check(sent==sorted(set(sent)) and len(sent)==r["uplink"]>=6 and sent[2]<r["onset"]<sent[3],
              "Picture sequence")
        check(r["ASR"]>0 and r["steps"]==0 and r["firstAction"]==-1 and r["untouched"],
              "Read-only comparison changed the canvas")
        check(len(set(r["expected"]))==len(r["expected"])==2,"Ambiguous poster titles")
        if r["mode"]=="seconds":
            references=[sum(t<=r["onset"]-offset for t in sent) for offset in (2000,5000)]
        elif r["mode"]=="pictures":
            check("第二张画面" in r["transcript"] and "第一张画面" in r["transcript"],"Bad frame command")
            references=[2,1]
        else:
            # Preserve the actual transcript. A native response without
            # bound images is a miss regardless of how much audio arrived.
            check("帧" not in r["transcript"] and r["references"]==[-1,-1] and
                  r["history"]==0 and not r["passed"],"Lost transcription error")
            continue
        check(references==r["references"]==[2,1] and r["history"]==2 and len(r["offsets"])==2
              and all(abs(ms+sent[n-1]-r["onset"])<=60 for n,ms in zip(references,r["offsets"])),
              "Timing disagrees with observed frames")
        check(r["elapsed"]>0 and r["down"]>=6400 and r["feedback"]==1 and
              r["observed"]==r["expected"] and r["passed"],"Wrong poster order or missing reply")
        if index>=2:
            check(r["updates"]>0 and len(sent)>6 and r["replans"]==0,"Live stream halted or restarted")
    print("frame comparisons",sum(r["passed"] for r in rows),"/",len(rows))
    return rows


def bookmark_comparisons():
    study = json.loads((DATA/"bookmarks.json").read_text())
    rows = study["attempts"]
    check(study["development"] and [r["order"] for r in rows] ==
          ["forward","reverse","reverse","forward"],"Incomplete bookmark sequence")
    check(len({r["binary"] for r in rows})==2 and rows[0]["binary"]==rows[1]["binary"]
          and rows[2]["binary"]==rows[3]["binary"],"Missing build boundary")
    for r in rows:
        sent,starts,ends,finals=(r[k] for k in ("sent","starts","ends","finals"))
        check(len(sent)==5 and len(starts)==len(ends)==len(finals)==2 and len(r["transcripts"])==2,
              "A mark and its question need two spoken turns")
        check(sent[0]<starts[0]<sent[1]<ends[0]<finals[0]<sent[2]<starts[1]<sent[3]<ends[1]<
              finals[1]<sent[4]<sent[0]+30000,"Screen did not change between both speech starts and finals")
        expected = [sum(ms<=start for ms in sent) for start in starts]
        if r["order"]=="reverse":
            expected.reverse()
        check(expected==r["used"] and len(set(r["titles"]))==len(r["titles"])==5,"Wrong comparison input")
        text = r["reply"]
        observed = [i for _,i in sorted((text.index(label),i) for i,label in enumerate(r["titles"],1)
                                        if label in text)]
        check(observed==r["observed"] and r["steps"]==0 and r["feedback"]==2 and r["elapsed"]>0 and
              min(r["firstAudio"],r["secondAudio"])>=6400,"Mismatched reply or missing feedback")
        check(r["passed"]==(observed==expected),"Bookmark result changed")
    print("spoken bookmarks",sum(r["passed"] for r in rows),"/",len(rows))
    return rows


def checklists(seen):
    bridge = runpy.run_path(str(ROOT / "Benchmarks/checklists.py"))
    completed = {}
    for file in sorted(DATA.glob("checklist-*.json")):
        bundle = json.loads(file.read_text())
        check(len(bundle["records"]) == 18, "Incomplete paired checklist trial")
        bridge["verify"](bundle)
        sources = {task["table"] for task in bundle["tasks"]}
        check(len(sources) == 6 and sources.isdisjoint(seen), "Reused table")
        seen.update(sources)
        print(file.stem)
        bridge["report"](bundle["records"])
        completed[file.stem.removeprefix("checklist-")] = bundle
    for suffix in ("ar", "as", "au"):
        development_checklist(bridge,completed[suffix],json.loads((DATA/("study-"+suffix+".json")).read_text()))


def development_checklist(bridge,old,study):
    # Keep every exploratory result separate from the first frozen attempt.
    # Reconstruct the hidden rows even on failures and early exits.
    check(study["basis"] == old["commit"], "Changed replay basis")
    keys = {r["index"]: r["key"] for r in old["records"]}
    check([r["index"] for r in study["trials"]] == list(range(6)), "Missing replay")
    for task,r in zip(old["tasks"], study["trials"]):
        checked, view = set(task["initial"]), "All"
        for event in r["events"]:
            if event in bridge["filters"]:
                view = event
            else:
                check(type(event) is int and event in range(6), "Invalid event")
                checked.symmetric_difference_update({event})
        rows = [[i,i in checked] for i in range(6)]
        shown = [i for i,active in rows if view == "All" or active == (view=="Completed")]
        trace = dict(rows=rows, shown=shown, filter=view, key=keys[r["index"]],
                     events=r["events"], domClockMS=r["inputMS"], issue="")
        check(bridge["D"]["grade"](task,trace)==r["grade"] and type(r["verified"]) is bool,"Changed development grade")
    print("development only",sum(t["grade"]["passed"] for t in study["trials"]),"of",len(study["trials"]))


def switch_reviews():
    data=json.loads((DATA/"switch-review.json").read_text())
    rows=data["runs"]
    check(data["unit"]=="ms" and [r["extraRead"] for r in rows]==[True,False,False,True], "voice run order")
    for i,r in enumerate(rows,1):
        check(r["index"]==i and r["previousSteps"]==1 and r["steps"]==["coast","starsOff"] and
              r["frames"]>=3 and min(r["audioUp"],r["audioDown"])>=6400 and r["goalMet"],"turn outcome")
        check(0 < r["firstAction"] <= r["readBack"] <= r["verified"] and
              0<r["overlap"]<3500 and r["cancel"]>0 and r["asr"]>0, "turn timing")
        check(0<=r["afterFinalMS"]["criteria"]<=r["firstAction"] and
              0<=r["afterFinalMS"]["plan"]<=r["firstAction"],"action before both readers")
    for enabled in (False,True):
        series=[r for r in rows if r["extraRead"]==enabled]
        print("switch prepare",enabled,"medians (ms)",{
            key:statistics.median(r["asr"]+r[key] for r in series) for key in ("firstAction","verified")},
            "after ASR",statistics.median(r["firstAction"] for r in series))
    return rows


def development_pairs(matched, *, replay=False):
    # The same utterances are useful for debugging. They never add to a
    # blind score, even when a newer client changes the page correctly.
    source = DATA/"voice-pairs-be.json"
    study = json.loads((DATA/"study-pairs.json").read_bytes())
    check(study["source"] == suite["digest"](source) and
          suite["digest"](DATA/"study-pairs.json") == "d8ff228d4391ffbe7ba1788edc486a154a65210be0c60f6f0be1a27accbe6893",
          "Changed development log")
    check([s["build"] for s in study["study"]] == [24,25,26,27],"Missing development clients")
    hashes = {}
    previous = datetime.fromisoformat(matched["receipts"][-1]["at"])
    for run in study["study"]:
        pins = run["pins"]
        hashes[run["build"]] = pins["apps"]["candidate"]
        check(pins["settings"]["binary"] == pins["apps"]["candidate"] and pins["asr"] == "dual"
              and pins["pool"] == matched["lock"]["candidate"]["pool"], "Unrecognized development setup")
        for item in run["records"]:
            idx = item["index"] - 1
            task = matched["schedule"][idx]["task"]
            r = item["result"]
            v = r["voice"]
            check(previous <= datetime.fromisoformat(item["start"]["at"]) <= datetime.fromisoformat(item["at"]),
                  "Overlapping development runs")
            previous = datetime.fromisoformat(item["at"])
            check(task["id"] == item["id"] == item["start"]["id"] and not item["issue"]
                  and r["observations"][0] == matched["prepared"][idx]["initial"]
                  and v["activeAtCorrection"] and v["dualASR"] and v["captureQueue"] and not v["injected"]
                  and suite["grade"](task, r) == item["score"] and suite["browser_trace"](task, r),
                  "Invalid development receipt")
            if replay:
                suite["replay_browser"](task, r)
            print("Paired speech development", run["build"], task["id"],
                  "raw",item["score"]["passed"],"onset",suite["grade"](task,r,at_onset=True)["passed"])
    return hashes


def replay_changes(matched, energy, *, replay=False):
    # Before the first request the page rejected over-wide labels. Prove
    # that the same draw, client order and numeric values were retained.
    lock = energy["lock"]
    previous = lock["preflight"]
    check(previous["lock"]["seed"] == lock["seed"] and previous["lock"]["candidate"]["apps"]
          == lock["candidate"]["apps"], "Changed seed or participant after preflight")
    original = json.loads(json.dumps(energy["schedule"]))
    for pair in original:
        task = pair["task"]
        def expand(label):
            return label.replace("·客厅 ", "·客厅温度 ").replace("·书房 ", "·书房温度 ")
        task["trial"]["initial"]["rows"] = list(map(expand,task["trial"]["initial"]["rows"]))
        task["oracle"]["first"] = expand(task["oracle"]["first"])
        task["oracle"]["final"] = list(map(expand,task["oracle"]["final"]))
    fingerprint = runpy.run_path(str(ROOT/"Benchmarks/voice_pairs.py"))["commit"]
    check(fingerprint([previous["lock"],original]) == previous["commitment"] ==
          "c904c29b8b2dcebab4579ed95af53d25a6e1ea7d53a9c6b108a28bfa5123639f", "Different preflight draw")
    data = DATA/"study-pairs-28.json"
    log = json.loads(data.read_bytes())
    waves = dict(be=matched,bf=energy)
    check(suite["digest"](data) == "6f025047e0f2ebd2a7f5cc988a3f594429a2439a8ae3ddf37b625a193130330f"
          and log["stimuli"] == [suite["digest"](DATA/f"voice-pairs-{w}.json") for w in waves]
          and len(log["runs"]) == len(log["receipts"]) == 3, "Missing development comparison")
    end = datetime.fromisoformat(energy["receipts"][-1]["at"])
    for (name,i), entry in zip(log["runs"],log["receipts"]):
        bundle = waves[name]
        task = bundle["schedule"][i-1]["task"]
        r = entry["result"]
        check(end <= datetime.fromisoformat(entry["start"]["at"]) <= datetime.fromisoformat(entry["at"])
              and task["id"] == entry["id"] == entry["start"]["id"]
              and r["observations"][0] == bundle["prepared"][i-1]["initial"]
              and r["voice"]["dualASR"] and r["voice"]["captureQueue"] and not r["voice"]["injected"]
              and suite["grade"](task,r) == entry["score"] and suite["browser_trace"](task,r),
              "Invalid follow-up")
        end = datetime.fromisoformat(entry["at"])
        if replay:
            suite["replay_browser"](task,r)
        print("Development build 28",task["id"],"raw",entry["score"]["passed"],
              "onset",suite["grade"](task,r,at_onset=True)["passed"])


def cadence():
    # One timestamp source per run. Do not mix clocks from different
    # processes or count audio time before the final was released.
    result = []
    baseline, previous, audio = None, None, None
    for filename in ("duplex-cadence.json","duplex-cadence-22.json"):
        detail = json.loads((DATA/filename).read_bytes())
        check(detail["test"] == sha256((ROOT/"Scripts/check-live.py").read_bytes()).hexdigest(), "Changed timing fixture")
        check(audio in (None,detail["audio"]),"Changed source clips")
        audio = detail["audio"]
        table = []
        records = detail["records"]
        check(len(records) == 12 and len(set(detail["audio"])) == 2,"Missing audio or timing data")
        for i,phase in enumerate([43,129,215,300,386,472]):
            runs = records[2*i:2*i+2]
            clients = ["baseline","debug"]
            if (i+len(result))%2: clients.reverse()
            check([r["client"] for r in runs] == clients, "Unbalanced timing order")
            row = dict(phase=phase)
            for r in runs:
                t = r["offsetUS"]
                check(r["phaseMS"] == phase and t["initial"]==0 and
                      0<t["final"]<min(t["changed"],t["feedback"]) and
                      abs(t["final"]%515000 - phase*1000)<30000, "Wrong interval")
                row[r["client"]] = {k:(t[k]-t["final"])/1000 for k in ["feedback","changed"]}
            table.append(row)
        result.append(table)
        check(len({r["binary"] for r in records}) == 2, "Identical binaries")
        for name in ("baseline","debug"):
            binaries = {r["binary"] for r in records if r["client"]==name}
            check(len(binaries)==1 and len(next(iter(binaries)))==64, "Build changed during timing")
            if name == "baseline":
                check(baseline in (None,binaries), "Baseline mismatch")
                baseline = binaries
            else:
                check(previous != binaries, "Repeated candidate")
                previous = binaries
        print(filename,[(k, [statistics.median(d[n][k] for d in table) for n in ("baseline","debug")])
                        for k in ("feedback","changed")])
    return result


if __name__ == "__main__":
    cadence()
    timed_pictures()
    frame_pairs()
    bookmark_comparisons()
    switch_reviews()
    versions = runpy.run_path(str(ROOT/"Benchmarks/revisions.py"))
    trial = json.loads((DATA/"revisions-ba.json").read_bytes())
    versions["verify"](trial)
    versions["C"]["report"](trial["records"],versions["agents"])
    paired = json.loads((DATA/"revisions-bb.json").read_bytes())
    versions["verify"](paired)
    check(paired["lock"]["pair"] and paired["lock"]["exclude"] == sorted(t["table"] for t in trial["tasks"]),
          "Do not reuse development tables in the later comparison")
    pins, new = (b["lock"]["candidate"] for b in (trial,paired))
    check(pins["baseline"] == new["baseline"] and pins["binary"] != new["binary"],
          "Different baseline or unchanged candidate")
    versions["C"]["report"](paired["records"],versions["roster"](paired["lock"]))
    files = sorted(DATA.glob("run-*.json"))
    check(len(files) >= 2, "missing campaigns")
    for file in files:
        regrade(file.stem, json.loads(file.read_text(encoding="utf-8")))
    voice_pairs = runpy.run_path(str(ROOT/"Benchmarks/voice_pairs.py"))
    matched = json.loads((DATA/"voice-pairs-be.json").read_bytes())
    check(matched["sealed"] == "587df66957a725a9e5dc9cd09105080a86347a30d60dc1634c6d635b8fdbf0d6"
          and matched["lock"]["candidate"]["apps"]["baseline"] == pins["baseline"],
          "Unrecognized paired speech stimuli or baseline")
    voice_pairs["verify"](matched)
    voice_pairs["stats"](matched)
    clients = development_pairs(matched)
    energy = json.loads((DATA/"voice-pairs-bf.json").read_bytes())
    check(energy["lock"].get("meters") and energy["lock"]["candidate"]["apps"] ==
          {"baseline":clients[25],"candidate":clients[27]}, "Unrecognized physical readings comparison")
    voice_pairs["verify"](energy)
    voice_pairs["stats"](energy)
    replay_changes(matched,energy)
    development = suite["review_development"](DATA/"study-voice.json")
    check([item[0] for item in development] == ["rank", "repair", "repair", "agreement", "proof-keys"],
          "Incomplete speech development log")
    print("Speech development only", development)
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
    checklists(table_history)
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
