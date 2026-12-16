#!/usr/bin/env python3
"""Score foreground trials from two independent clocks. No access to other apps."""
import argparse
import hashlib
import json
import sys
from pathlib import Path

HOME = Path.home() / "Library/Application Support/DiveBench"
LIMIT = 45000
TARGETS = [["松林"], ["骑行"], ["月光", "海风"], ["展开选项", "蓝调"], ["核对"], [], ["红色"]]
KINDS = {"ready", "hint", "button", "background", "late", "reveal", "edited", "closed"}


def check(condition, message):
    if not condition:
        raise ValueError(message)


def score(lines, start, end, *, confirm=False, review_ms=None, attempts=1):
    """Start is immediately before dispatching Return. End is when the input tool returns."""
    check(type(start) is type(end) is int and 0 <= end - start <= 2500, "Invalid dispatch interval")
    groups = {}
    for line in lines:
        row = json.loads(line)
        check(row["suite"] == "desk-v1" and row["event"] in KINDS, "Invalid receipt")
        check(all(type(row[k]) is int for k in ("trial", "task", "wall", "uptime", "seq"))
              and type(row["hint"]) is bool and isinstance(row["choice"], str), "Bad event format")
        if row["trial"] not in groups:
            check(row["event"] == "ready" and row["phase"] == "ready" and row["seq"] == 1,
                  "Missing trial header")
            if groups:
                prior = next(reversed(groups))
                check(row["trial"] > prior and row["wall"] >= groups[prior][-1]["wall"], "Out-of-order trial")
        else:
            check(row["event"] != "ready" and row["trial"] == next(reversed(groups)), "Repeated trial")
        groups.setdefault(row["trial"], []).append(row)
    check(type(attempts) is int and 1 <= attempts <= 8, "Invalid attempt count")
    ready = [r for r in groups.values() if r[0]["wall"] <= start]
    check(ready, "No trial armed at this time")
    selected = list(groups.values())[len(ready) - 1:len(ready) - 1 + attempts]
    check(len(selected) == attempts, "Missing retry receipt")
    batch = [r for group in selected for r in group]
    first = batch[0]
    task, layout = first["task"], first["layout"]
    check(first["event"] == "ready" and 1 <= task <= 7 and layout in ("A", "B", "C"), "Bad trial header")
    target = TARGETS[task - 1] if task != 6 else [{"A": "南区", "B": "北区", "C": "东区"}[layout]]
    previous = first
    clicks, events, final_run = [], [], []
    position = 0
    for row in batch:
        if row["event"] == "ready" and row is not first:
            check(previous["phase"] == "failed" and previous["event"] == "button", "Not a retry after an error")
            check(row["trial"] == previous["trial"] + 1 and row["wall"] - start <= LIMIT, "Invalid retry")
            events.append(dict(ms=row["wall"] - start, event="retry"))
            position = 0
            final_run = []
        position += 1
        check(not row["hint"] and row["event"] != "hint", "Prompt was visible. Reset and repeat.")
        check(row["task"] == task and row["layout"] == layout and row["seq"] == position, "Missing event")
        check(row["wall"] >= previous["wall"] and row["uptime"] >= previous["uptime"], "Clock reversal")
        skew = row["wall"] - previous["wall"] - row["uptime"] + previous["uptime"]
        drift = row["wall"] - first["wall"] - row["uptime"] + first["uptime"]
        check(abs(skew) <= 100 and abs(drift) <= 100, "Clock discontinuity")
        previous = row
        check(row["event"] != "closed" or row["wall"] > start, "Session already closed")
        if row["event"] in ("ready", "closed"):
            continue
        offset = row["wall"] - start
        check(offset >= 0 or row["event"] == "background", "Action before submit. Reset and repeat.")
        if offset < 0 or offset > LIMIT:
            continue
        if row["event"] == "edited":
            check(task == 5 and not final_run, "Unexpected edit")
        if row["event"] == "reveal":
            check(task == 4 and len(final_run) == 1 and final_run[-1]["phase"] == "waiting"
                  and row["phase"] == "visible", "Unexpected reveal")
        event = dict(ms=offset, event=row["event"])
        if row["event"] == "button":
            check(len(final_run) < len(target) and row["choice"] and
                  (not final_run or final_run[-1]["phase"] not in ("passed", "failed")), "Extra button")
            expected = ("passed" if len(final_run) + 1 == len(target) else "moved" if task == 3 else "waiting")
            correct = row["choice"] == target[len(final_run)]
            check(row["phase"] == (expected if correct else "failed") or
                  (task == 5 and row["phase"] == "failed"), "Unexpected button phase")
            event.update(label=row["choice"], phase=row["phase"])
            clicks.append(event)
            final_run.append(event)
        events.append(event)
    passed = bool(final_run) and final_run[-1]["phase"] == "passed"
    if passed:
        check([c["label"] for c in final_run] == target, "Host disagrees on target")
        if task == 4:
            reveals = [e["ms"] for e in events if e["event"] == "reveal" and e["ms"] >= final_run[0]["ms"]]
            check(len(reveals) == 1 and final_run[0]["ms"] + 840 <= reveals[0] <= final_run[1]["ms"], "Invalid wait")
    result = ("recovered" if passed and attempts > 1 else "pass" if passed else "wrong"
              if final_run and final_run[-1]["phase"] == "failed" else "incomplete")
    first_ms = clicks[0]["ms"] if clicks else None
    first_action = next((r["ms"] for r in events if r["event"] in ("button", "edited")), None)
    total_ms = clicks[-1]["ms"] if passed else None
    if review_ms is not None:
        check(type(review_ms) is int and 0 <= review_ms <= (total_ms if passed else LIMIT), "Invalid review duration")
    source = hashlib.sha256(json.dumps([r for r in batch if r["event"] != "closed"],
                                       ensure_ascii=False, sort_keys=True).encode()).hexdigest()
    return dict(task=task, layout=layout, result=result, firstButtonMS=first_ms, firstActionMS=first_action,
                completeMS=total_ms, dispatchCallMS=end - start, reviewed=confirm or review_ms is not None,
                reviewMS=review_ms, events=events, receiptSHA256=source)


def run():
    p = argparse.ArgumentParser(description="用提交按键前后的毫秒时间与同机实测收据配对，输出单行匿名成绩。")
    p.add_argument("runner", help="助手和版本")
    p.add_argument("start_ms", type=int)
    p.add_argument("end_ms", type=int)
    p.add_argument("--log", type=Path, help="指定本机收据，省略时读最近一次运行")
    p.add_argument("--reviewed", action="store_true", help="含手动或工具点选授权")
    p.add_argument("--review-ms", type=int, help="客户端记录的确认等待总时长，仅用于拆解总耗时")
    p.add_argument("--attempts", type=int, default=1, help="仅在确认客户端自行重开相同题目时合并连续的重试")
    args = p.parse_args()
    path = args.log or max(HOME.glob("*.jsonl"), key=lambda f: f.stat().st_mtime_ns, default=None)
    check(path is not None and path.stat().st_size < 5_000_000, "No receipts or oversized file")
    data = score(path.read_text().splitlines(), args.start_ms, args.end_ms, confirm=args.reviewed,
                 review_ms=args.review_ms, attempts=args.attempts)
    print(json.dumps(dict(runner=args.runner, **data), ensure_ascii=False))


if __name__ == "__main__":
    try:
        run()
    except (OSError, KeyError, TypeError, ValueError) as exc:
        sys.exit(str(exc))
