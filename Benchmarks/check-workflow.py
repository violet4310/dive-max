#!/usr/bin/env python3
"""Check the independent scorer without launching a desktop app or using a provider."""
from pathlib import Path
import runpy

module = runpy.run_path(str(Path(__file__).resolve().parents[1] / "Scripts/workflow-blind.py"))
generate, grade = module["generate"], module["grade"]
available = module["available_console"]
assert not available({})
assert not available({"IOConsoleUsers":[{"kCGSSessionOnConsoleKey":True, "CGSSessionScreenIsLocked":True}]})
assert not available({"IOConsoleUsers":[{"kCGSSessionOnConsoleKey":False}]})
assert available({"IOConsoleUsers":[{"kCGSSessionOnConsoleKey":True}]})
for seed in range(100):
    extra = module["transfer"](seed)
    assert len({t["id"] for t in extra}) == len(extra) == 10
    tasks = generate(seed)
    assert not {t["id"] for t in tasks} & {t["id"] for t in extra}
    assert len(set(t["id"] for t in tasks)) == len(tasks) == 15
    novel = module["challenge"](seed)
    fresh = module["holdout"](seed)
    assert len(set(x["id"] for x in tasks + extra + novel + fresh)) == 49
    assert module["lists"](seed) == [t for t in tasks if "oracle" in t]
    for task in tasks + extra + novel + fresh:
        assert not grade(task, {})["passed"]
        if "oracle" not in task:
            state = dict(episodes=1, raw=1, done=True)
            moves = ["type field", "click Submit"]
            wrong = dict(state, raw=0.95)
        else:
            oracle = task["oracle"]
            view, final, first = oracle["view"], oracle["final"], oracle["first"]
            given = task["trial"]["initial"]
            rows = given["rows"]
            assert len(set(rows)) == len(rows)
            checked = {rows[i] for i in given["completed"]}
            moves = []
            if first:
                assert first not in checked
                moves.append(first)
                checked.add(first)
            moves.extend(sorted(checked.symmetric_difference(final)))
            if view != "All":
                moves.append(view)
            visible = [name for name in rows if view == "All" or ((name in final) == (view == "Completed"))]
            state = dict(filter=view, rows=[[name, name in final] for name in rows], shown=visible)
            wrong = dict(state, rows=state["rows"][:-1])
        result = dict(state=state, steps=len(moves), sequence=moves, verified=True,
                      corrected="correction" in task["trial"])
        assert grade(task, result)["passed"]
        if "oracle" in task:
            witnessed = dict(state,events=moves)
            assert grade(task,dict(result,state=witnessed))["passed"]
            extra = dict(state,events=["unexpected"]+moves)
            flags = grade(task,dict(result,state=extra))
            assert flags["objective"] and not flags["minimal"] and not flags["passed"]
            assert not grade(task,dict(result,state=dict(witnessed,unknown=0)))["objective"]
        assert grade(task, dict(result, state=wrong))["falseSuccess"]
        assert not grade(task, dict(result, verified=False))["passed"]
        assert not grade(task, dict(result, sequence=moves + [moves[-1]], steps=len(moves)+1))["passed"]
    # Independently recover the answer from the displayed labels.
    # The actor does not receive this table or the source question.
    records = module["records"](seed)
    assert len({t["id"] for t in records}) == len(records) == 3
    dates = set()
    for entry in records:
        initial = entry["trial"]["initial"]
        choices = initial["rows"]
        rows = [s.split(" · ") for s in choices]
        assert len(rows) == len(set(choices)) == 6 and entry["captureQueue"]
        a = [r[1].split()[-1] for r in rows]
        b = [int(r[2].split()[-1]) for r in rows]
        if entry["id"] != "weight-cut":
            assert not dates.intersection(r[0] for r in rows)
            dates.update(r[0] for r in rows)
        if entry["id"] == "rental-mix":
            first = a.index(max(a, key=int))
            end = {first} | set(sorted(set(range(6))-{first}, key=b.__getitem__)[:2])
        elif entry["id"] == "daily-groups":
            first = b.index(max(b))
            end = set()
            for i in sorted(range(6),key=b.__getitem__):
                if not any(a[i]==a[j] for j in end):
                    end.add(i)
        else:
            first = b.index(max(b))
            end = set([i for i in sorted(range(6),key=lambda i:-int(a[i])) if b[i]<=3000][:2])
        assert first not in initial["completed"] and len(set(initial["completed"]) & end)==1
        assert choices[first]==entry["oracle"]["first"] and sorted(choices[i] for i in end)==entry["oracle"]["final"]
        assert not grade(entry, {})["passed"]
    voice = module["spoken"](seed)
    assert len(voice) == len({x["id"] for x in voice}) == 3
    for entry in voice:
        assert not grade(entry, {})["passed"]
        assert entry["spoken"] and entry["pixels"] and entry["trial"]["correction"]
        initial = entry["trial"]["initial"]
        assert initial["rows"].index(entry["oracle"]["first"]) not in initial["completed"]

stream = dict(speechStart=[30, 160], clipEnd=[90, 220], final=[110, 230], transcripts=["a", "b"],
              dispatch=[140, 260], frames=[10, 175, 270], interrupted=170, duringTask=True,
              atInterruption=1, turns=2, borrowed=[True, True], feedback=1, audioIn=44,
              completed=290, afterReplyBytes=4, firstReply=300)
duplex = module["duplex_pass"]
result = dict(steps=2, approvals=2, voice=stream)
assert duplex(result)
for wrong in [dict(turns=1), dict(borrowed=[True, False]), dict(dispatch=[140, 212]),
              dict(afterReplyBytes=0), dict(frames=[10, 270]), dict(duringTask=False),
              dict(atInterruption=2), dict(feedback=2), dict(transcripts=["a", ""]), dict(interrupted=220)]:
    assert not duplex(dict(result, voice=dict(stream, **wrong)))
# Distinguish a late reply from a late action and an extra authorization
# from an extra click. All three can produce the same final checkboxes.
web = dict(stream, sharedPage=[True,True], borrowed=[], forwarded=[130,250],
           reviewTimes=[120,240], reviewNames=["one","two"])
episode = dict(result, sequence=["one","two"],voice=web)
assert duplex(episode,offscreen=True)
captured = dict(web,activeAtCorrection=True,captureVeto=167,duringTask=False)
assert not duplex(dict(episode,voice=captured),offscreen=True)
assert duplex(dict(episode,voice=captured),offscreen=True,at_onset=True)
for bad in [dict(activeAtCorrection=False),dict(captureVeto=-1),dict(captureVeto=159),
            dict(captureVeto=171),dict(turns=1),dict(reviewTimes=[120,159,240]),
            dict(forwarded=[130,164]),dict(atInterruption=2),dict(feedback=0)]:
    assert not duplex(dict(episode,voice=dict(captured,**bad)),offscreen=True,at_onset=True)
for bad in [dict(sharedPage=[True,False]), dict(forwarded=[150,250]),dict(forwarded=[130,227]),
            dict(reviewTimes=[129,160,245]),dict(reviewNames=["two","one"]),dict(reviewTimes=[131,245])]:
    assert not duplex(dict(episode,voice=dict(web,**bad)),offscreen=True)
print("PASS 4,900 workflow scoring fixtures and 600 speech task draws")
