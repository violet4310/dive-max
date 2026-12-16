#!/usr/bin/env python3
"""One isolated foreground-preserving test at a time. Build with Scripts/swift.sh build first."""

import argparse
import hashlib
import json
import os
import subprocess
import sys
from pathlib import Path

root = Path(__file__).resolve().parents[1]
bin_path = root / ".build/debug/DiveMax"
parser = argparse.ArgumentParser(description="同屏竞速 · 独立 WebKit 子进程，每次一项")
parser.add_argument("task", choices=["1", "2", "3", "4", "5", "export"])
parser.add_argument("--layout", choices=["A", "B", "C"], default="A")
parser.add_argument(
    "--cloud", action="store_true", help="第二项调用胜算云 API，可能计费。仅发送内置测试网页控件和题目。"
)
args = parser.parse_args()
if (args.task == "2") != args.cloud:
    parser.error("第 2 项需要明确传入 --cloud，其他项不需要。")
if not bin_path.is_file():
    parser.error("请先运行 ./Scripts/swift.sh build")
folder = root / ".build/arena-results" / args.layout
folder.mkdir(parents=True, exist_ok=True)
identity = hashlib.sha256(bin_path.read_bytes() + (root / "同屏竞速.html").read_bytes()).hexdigest()

if args.task == "export":
    rows = []
    for i in range(1, 6):
        path = folder / (str(i) + ".json")
        if not path.exists():
            parser.error(f"布局 {args.layout} 缺少第 {i} 项")
        item = json.loads(path.read_text())
        if item["build"] != identity or item["score"]["id"] != i or item["layout"] != args.layout:
            parser.error(f"第 {i} 项对应不同版本或布局")
        rows.append(item["score"])
    output = folder / "Dive-Max.json"
    run = {
        "suite": "dive-bench-1",
        "runner": "Dive Max · 测试窗自动确认",
        "layout": args.layout,
        "rows": rows,
    }
    output.write_text(json.dumps(run, indent=2, ensure_ascii=False) + "\n")
    print(output)
    sys.exit(0)

task = int(args.task)
cmd = [bin_path, "--probe", f"--arena={task}", "--layout=" + args.layout]
if args.cloud:
    cmd.append("--cloud")
env = dict(os.environ, CU_EVAL_TASK=f"dive-web-{args.layout}-{task}")
result = subprocess.run(cmd, check=False, cwd=root, text=True, capture_output=True, timeout=70, env=env)
print(result.stdout, end="")
if result.stderr:
    print(result.stderr, file=sys.stderr, end="")
lines = result.stdout.splitlines()
scores = [json.loads(row[len("PAGE_SCORE ") :]) for row in lines if row.startswith("PAGE_SCORE ")]
path = folder / f"{task}.json"
# Do not carry a stale success into a subsequent export after a failed run.
if (
    result.returncode
    or len(scores) != 1
    or scores[0]["id"] != task
    or "PASS · foreground preserved" not in lines
):
    path.unlink(missing_ok=True)
    sys.exit("未能独立核实本项，已阻止导出。请查阅窗口和执行回执。")
body = {"build": identity, "layout": args.layout, "score": scores[0], "log": lines}
path.write_text(json.dumps(body, indent=2, ensure_ascii=False) + "\n")
