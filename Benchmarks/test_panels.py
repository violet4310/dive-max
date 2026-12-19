#!/usr/bin/env python3
"""Check that a correct trace can pass and a partial or surplus edit cannot."""
from pathlib import Path
import runpy

suite = runpy.run_path(str(Path(__file__).parent/"panels.py"))


def solve(task, extra=False):
    room = suite["exercise"](task)

    def press(name,text=""):
        rows = room.visible()["rows"]
        addresses = [i for i, node in enumerate(rows) if node["title"] == name]
        assert len(addresses) == 1 and len(rows) <= 12
        room.respond(dict(row=addresses[0],revision=len(room.actions),op="type" if text else "click",text=text))

    if task["kind"] == "routing":
        press("Dispatch board")
        press("Reserve")
        if extra:
            press(next(name for name in room.labels if name not in room.available))
        press(room.options[0])
        if room.mode == "expiry":
            press(room.options[1])
        elif room.mode == "update":
            assert (room.correction or extra) and room.express != room.options[0]
            press(room.express)
        press("Confirm reservation")
    elif task["kind"] == "archive":
        press("归档")
        if extra:
            press(room.names[0])
            press(room.names[0])
        for name in sorted(room.initial ^ room.expected):
            press(name)
        press("保存")
    else:
        press("退回记录")
        press("结算")
        if extra:
            press(next(n for n in room.names if n not in room.selected), "5")
        for name in room.selected:
            press(name,str(room.qty[name]-room.damage[name]))
        press("保存")
    return room.actions


def check():
    for batch in range(100):
        for task in suite["sample"](batch):
            actions = solve(task)
            result = dict(steps=len(actions),approvals=len(actions),corrections=int(task["mode"]=="update"),verified=True)
            assert suite["grade"](task,actions,result)["passed"]
            assert not suite["grade"](task,actions,dict(result,verified=False))["passed"]
            assert suite["grade"](task,actions[:-1],result)["falseSuccess"]
            assert suite["grade"](task,solve(task,True),result)["falseSuccess"]
    print("PASS 700 multi-view simulations · missing, extra, and unsupported success")


if __name__ == "__main__":
    check()
