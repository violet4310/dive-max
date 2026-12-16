#!/usr/bin/env python3
"""Recompute the same-machine comparison from relative, public receipts."""
import csv
import hashlib
import json
import re
import statistics
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "Benchmarks"))
from score import LIMIT, check, score

DATA = ROOT / "Research/measurements/desktop"
DIST = ROOT / "dist"
ORDER = ["A"+str(i) for i in range(1, 8)] + ["B"+str(i) for i in range(1, 8)] + ["C"+str(i) for i in range(7, 0, -1)]


def verify_files():
    files = {"suite.json", "manual-retest.json", "skydive.json", "dive091.json", "dive010.json", "dive011.json"}
    manifest = (DATA / "SHA256SUMS").read_text().splitlines()
    check(len(manifest) == len(files), "Missing data manifest entries")
    for line in manifest:
        digest, name = line.split("  ")
        check(name in files, "Unexpected data file")
        check(hashlib.sha256((DATA/name).read_bytes()).hexdigest() == digest, f"Data changed: {name}")
        files.remove(name)
    suite = json.loads((DATA/"suite.json").read_text())
    text = (ROOT/"Benchmarks/Desk/Trial.swift").read_text().split("static let layouts")[0]
    prompts = re.findall(r'^\s+"([^"]+)",', text, re.M)
    check(suite["limitMS"] == LIMIT and suite["delayMS"] == 850 and len(prompts) == 7
          and [t["goal"] for t in suite["tasks"]] == prompts, "Task list mismatch")
    check(set(suite["clients"]) == {"skydive", "dive091", "dive010", "dive011"}, "Client mismatch")
    for client in suite["clients"].values():
        check(re.fullmatch("[0-9a-f]{64}", client["sha256"]), "Missing binary digest")
    return suite


def judge(client, seen):
    raw = json.loads((DATA/f"{client}.json").read_text())
    ids = ORDER[:4] if client == "dive091" else ORDER
    check([a["id"] for a in raw] == ids, "Missing or incorrectly ordered trials")
    rows = {}
    for attempt in raw:
        key, records = attempt["id"], attempt["receipts"]
        digest = attempt["receiptSHA256"]
        check(re.fullmatch("[0-9a-f]{64}", digest) and digest not in seen, "Missing or duplicated receipt")
        seen.add(digest)
        check(records[0]["trial"] == 1 and records[0]["wall"] == records[0]["uptime"] <= 0,
              "Incomplete or unaligned header")
        scored = score(map(json.dumps, records), 0, attempt["dispatchCallMS"],
                       attempts=records[-1]["trial"], review_ms=attempt["reviewMS"])
        check(scored["layout"]+str(scored["task"]) == key, "ID mismatch")
        # The hash in the source refers to the original clock origin. The
        # reproducible hash covers the same rows with the origin removed.
        scored["relativeSHA256"] = scored.pop("receiptSHA256")
        scored.update(id=key, receiptSHA256=digest, note=attempt.get("note", ""))
        if client in ("dive010", "dive011") and scored["result"] == "pass":
            check(scored["reviewed"] == (scored["task"] in (2, 5, 6, 7)), "Missing review")
        rows[key] = scored
    return rows


def main():
    suite = verify_files()
    seen = set()
    runs = {key: judge(key, seen) for key in suite["clients"]}
    retest = json.loads((DATA/"manual-retest.json").read_text())
    check(retest["id"] == "B6" and retest["client"] == "dive010" and not retest["startKnown"]
          and retest["choice"] == "北区" and retest["phase"] == "passed", "Unexpected retest")
    payload = dict(suite=suite, runs=runs, retest=retest)
    html = (ROOT/"Research/desktop.html.in").read_text()
    check(html.count("__DESK_TRIALS__") == 1, "Invalid report template")
    data = json.dumps(payload, ensure_ascii=False, separators=(",", ":")).replace("<", r"\u003c")
    DIST.mkdir(exist_ok=True)
    (DIST/"原版同机对比.html").write_text(html.replace("__DESK_TRIALS__", data))
    with (DIST/"同机逐项.csv").open("w", newline="", encoding="utf-8-sig") as handle:
        out = csv.writer(handle)
        out.writerow(["client", "version", "layout", "task", "title", "result", "first_button_ms", "complete_ms",
                      "review_ms", "return_call_ms", "events", "relative_sha256", "note"])
        for client, rows in runs.items():
            for r in rows.values():
                out.writerow([client, suite["clients"][client]["version"], r["layout"], r["task"],
                              suite["tasks"][r["task"]-1]["title"], r["result"], r["firstButtonMS"], r["completeMS"],
                              r["reviewMS"], r["dispatchCallMS"], json.dumps(r["events"], ensure_ascii=False),
                              r["relativeSHA256"], r["note"]])
    for name, rows in runs.items():
        done = [key for key in rows if rows[key]["completeMS"] is not None]
        our = [rows[k]["completeMS"] for k in done]
        them = [runs["skydive"][k]["completeMS"] for k in done]
        print(f"{name:9}  {len(done):2}/{len(rows):2}   median {statistics.median(our):6} ms"
              f"   paired Skydive {statistics.median(them):6} ms   faster {sum(a<b for a,b in zip(our,them))}")
    print(f"PASS · {len(seen)} independently re-scored records and one untimed retest")


if __name__ == "__main__":
    main()
