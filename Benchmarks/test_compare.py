#!/usr/bin/env python3
"""Offline checks for the bounded action adapter and the independent grader."""
from pathlib import Path
import runpy
import sys

suite = runpy.run_path(str(Path(__file__).with_name("compare.py")))
runner = suite["runner"]


def test_actions():
    rows = [dict(role="button", box=[0,0,100,20]), dict(role="label", box=[0,30,100,20])]
    view = dict(rows=rows)
    resolve = runner["resolve"]
    assert resolve(view, dict(x=0, y=0)) == 0
    assert resolve(view, dict(row=0)) == 0
    for event in (dict(row=False), dict(row=-1), dict(row=1), dict(row=2),
                  dict(x=24,y=31), dict(x=100,y=15), dict(x=2,y=20)):
        assert resolve(view, event) is None
    rows.append(dict(role="toggle", box=[10,10,100,20]))
    assert resolve(view, dict(x=15,y=15)) is None
    nested = [dict(role="button",box=box) for box in
              ([0,0,190,80],[120,12,60,56],[130,16,40,24],[130,40,40,24])]
    point = dict(x=151, y=30)
    assert resolve(dict(rows=nested),point)==2
    assert resolve(dict(rows=nested),dict(x=151,y=40))==3
    assert resolve(dict(rows=nested[::-1]),point)==1
    assert resolve(dict(rows=nested+[nested[2]]),point) is None
    assert resolve(dict(rows=nested+[dict(role="button", box=[148,29,130,65])]),point) is None
    assert resolve(dict(rows=nested+[dict(role="label", box=[149,28,4,4])]),point) is None
    assert resolve(dict(rows=nested),dict(row=1))==1


def test_replay():
    tasks = suite["tasks"]
    jobs = tasks["sample"](909)
    assert len({tuple(job["order"]) for job in jobs}) == 6
    assert len({job["table"] for job in jobs if "table" in job}) == 4
    for task in jobs:
        if task["kind"] == "reference":
            tabs = 1 + (tasks["table"]["TABLES"][task["table"]]["rows"]+5)//6
            meta = dict(tabs=tabs, options=5, correct=2)
            submit = tabs+5
            def grade(rows):
                actions = [dict(revision=i, op="click", row=row, text="") for i, row in enumerate(rows)]
                return suite["replay"](task, dict(layout=meta, actions=actions), False)
            assert grade([tabs-1, tabs+2, submit])
            assert not grade([tabs-1, tabs, submit])
            assert not grade([tabs-1, tabs+2, tabs+2, submit])
            assert not grade([tabs-1, tabs+2])
            for invalid in ([tabs+2, submit], [tabs-1, submit], [tabs-1, tabs+2, submit, submit]):
                try:
                    grade(invalid)
                except ValueError:
                    continue
                raise AssertionError("Invalid action sequence")
        else:
            page = tasks["workspace"](task)
            start = suite["stamp"](page.visible())
            assert not suite["replay"](task,dict(actions=[], layout={}, initial=start),False)


def test_web_audit():
    # A matching image does not excuse a different control list. Missing
    # participants and guessed completion times must never become a report.
    import json
    from copy import deepcopy
    folder = Path(__file__).resolve().parent
    verify = runpy.run_path(str(folder/"web_compare.py"))["verify"]
    original = json.loads((folder.parent/"Research/measurements/agent-012/web-ay.json").read_bytes())
    def invalid(change):
        sample = deepcopy(original)
        change(sample["records"])
        try:
            verify(sample)
        except ValueError:
            return
        raise AssertionError("Corrupt web report accepted")
    invalid(lambda rows: rows.pop())
    invalid(lambda rows: rows[1]["counts"].__setitem__(0,rows[1]["counts"][0]+1))
    invalid(lambda rows: rows[0].update(elapsed=-1))
    invalid(lambda rows: rows[0].update(objective=1))
    invalid(lambda rows: rows[0].update(requests=33))
    verify(dict(original,records=[]),partial=True)


def test_adapter():
    # Exercise both real loops against a local scripted transport. No key,
    # upstream connection, personal application or human data is required.
    suite["setup"]["check"]()

    class Board:
        goal = "Press Start once."

        def __init__(self):
            self.actions = []

        def visible(self):
            return dict(revision=len(self.actions), pixels=True,
                        rows=[dict(title="Started" if self.actions else "Ready", role="label"),
                              dict(title="Start", role="button", state="selected" if self.actions else "")])

        def respond(self, action):
            assert action == dict(revision=0, op="click", row=1, text="")
            self.actions.append(action)

        def objective(self):
            return len(self.actions) == 1

    results = [runner["peer_run"](peer, Board()) for peer in ("freefall","opensky")]
    assert all(r["objective"] and r["reason"] in ("done","answer")
               and not r["missed"] and not r["failed"] for r in results)
    assert results[0]["frames"] == results[1]["frames"]


if __name__ == "__main__":
    test_actions()
    test_replay()
    test_web_audit()
    if sys.argv[1:] == ["--adapters"]:
        test_adapter()
    print("PASS · isolated click boundaries and independent scoring")
