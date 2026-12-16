#!/usr/bin/env python3
"""Build an offline comparison from the actual paired and voice receipts."""

import json
import re
import sys
from base64 import b64encode
from hashlib import sha256
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from geometry import overlap

root = Path(__file__).resolve().parents[1]
data = root / "Research/measurements"
records = data / "paired"
pins = json.loads((root / "Research/Opensky/adapter.json").read_text())
images = [(records / f"{i}.jpg").read_bytes() for i in range(1, 4)]


def paired(name):
    rows = []
    builds = set()
    streaming = name == "stream"
    if streaming:
        snapshot = json.loads((records / "stream-manifest.json").read_text())
    words = ("ALPINE", "TIDAL", "DUNES")
    for i, word in enumerate(words * (2 if streaming else 1), 1):
        path = records / f"{name}-{i}.jsonl"
        meta, a, b = map(json.loads, path.read_text().splitlines())
        image_id = (i - 1) % len(words)
        assert meta["live"] and meta["poster"] == image_id + 1 and meta["opensky"] == pins["sha"]
        assert meta["sha256"] == sha256(images[image_id]).hexdigest()
        model = "ali/qwen3.5-flash" if name in ("qwen", "stream") else "google/gemini-3.1-flash-lite"
        assert meta["model"] == model
        builds.add(meta["dive"])
        assert {a["client"], b["client"]} == {"opensky", "dive"}
        if streaming:
            assert meta["gateway"] == "Vercel" and a["client"] == ("opensky" if i % 2 else "dive")
            assert snapshot["runs"][path.name] == sha256(path.read_bytes()).hexdigest()
            for key in ("gateway", "adapter", "relay", "opensky", "dive", "model"):
                assert meta[key] == snapshot[key]
        for client in (a, b):
            assert client["text"] == word and client["ok"] and client["calls"] == 1
            assert client["x"] == client["y"] == 500 and client["ms"] > 0
            assert client["stream"] == (streaming or client["client"] == "dive")
            if streaming:
                assert client["sse"] is True and client["bodyReads"] >= 2
                assert 0 < client["headersMS"] <= client["firstBodyMS"] <= client["ms"]
        row = dict(word=word, file=path.name, first=a["client"], **{x["client"]: x["ms"] for x in (a, b)})
        if streaming:
            row["body"] = {x["client"]: x["firstBodyMS"] for x in (a, b)}
        rows.append(row)
    assert len(builds) == 1
    return rows


def voice(tag):
    receipt = (data / "changing-screen" / (tag + ".txt")).read_text()
    tool, final, label, total = re.search(
        r"first tool (\d+) ASR final (\d+) label (\d+|none) completion (\d+)", receipt
    ).groups()
    preview = int(re.search(r"preview (\d+)", receipt).group(1))
    passed = "PASS ·" in receipt
    assert passed == label.isnumeric()
    if tag.startswith("fast-"):
        commit, uploaded = re.search(
            r"local endpoint true commit (\d+) uploaded (\d+)", receipt
        ).groups()
        assert int(commit) >= 0 and int(uploaded) >= 231694 and passed
    assert "frames 2" in receipt and "PCM 231694" in receipt
    setup = int(re.search(r"setup (\d+)", receipt).group(1))
    return {
        "key": tag,
        "setup": setup,
        "tool": int(tool),
        "preview": preview,
        "final": int(final),
        "label": int(label) if passed else None,
        "total": int(total),
        "ok": passed,
    }


def charts():
    seen = set()
    rows = []
    for i in range(1, 4):
        base = data / "charts" / f"qwen-{i}"
        meta, a, b = map(json.loads, base.with_suffix(".jsonl").read_text().splitlines())
        raw = base.with_suffix(".jpg").read_bytes()
        assert meta["sha256"] == sha256(raw).hexdigest()
        assert meta["chart"] == i and meta["opensky"] == pins["sha"]
        assert meta["model"] == "ali/qwen3.5-flash" and meta["live"]
        assert {a["client"], b["client"]} == {"opensky", "dive"}
        seen.add(meta["dive"])
        expected = meta["target"]
        for sample in (a, b):
            assert sample["calls"] == 1 and sample["ms"] > 0
            score = overlap(sample, expected)
            assert sample["iou"] == score and sample["ok"] == (score >= 0.6)
        rows.append(
            dict(
                image="data:image/jpeg;base64," + b64encode(raw).decode(),
                target=expected,
                file=base.name + ".jsonl",
                first=a["client"],
                **{x["client"]: x for x in (a, b)},
            )
        )
    assert len(seen) == 1
    return rows


def web_trials():
    out = []
    folder = data / "web-actions"
    builds = set()
    start = None
    for i, layout in enumerate("ABC", 1):
        key = f"qwen-{i}"
        meta, a, b = map(json.loads, (folder / (key + ".jsonl")).read_text().splitlines())
        assert meta["adapter"] == sha256((folder / "adapter.cjs").read_bytes()).hexdigest()
        assert meta["layout"] == layout and meta["opensky"] == pins["sha"]
        assert meta["web"] == sha256((root / "同屏竞速.html").read_bytes()).hexdigest()
        assert meta["live"] and meta["model"] == "ali/qwen3.5-flash"
        assert {a["client"], b["client"]} == {"opensky", "dive"}
        builds.add((meta["goal"], meta["dive"]))
        raw = [(folder / f"{key}-{j}.jpg").read_bytes() for j in range(2)]
        if start is None:
            start = raw[0]
        assert start == raw[0]
        expected = [sha256(frame).hexdigest() for frame in raw]
        fields = [json.loads((folder / f"{key}-{j}.json").read_text())["observations"] for j in range(2)]
        assert [len(group) for group in fields] == [1, 6]
        for client in (a, b):
            assert client["foreground"] and client["frames"] == expected[: len(client["frames"])]
            assert len(client["seen"]) == client["calls"] and client["calls"] in (1, 2)
            if client["ok"]:
                assert client["score"]["id"] == 2 and client["score"]["outcome"] == "ok"
                assert client["end"]["outcome"] == "ok" and client["seen"] == [0, 1]
                assert [c["button"] for c in client["clicks"]] == ["起跑", "骑行"]
                assert 0 < client["clicks"][0]["ms"] < client["clicks"][1]["ms"] <= client["end"]["ms"]
                for buttons, click in zip(fields, client["clicks"]):
                    match = min(
                        buttons,
                        key=lambda item: sum(
                            (item["pos"][j] - click[k]) ** 2 for j, k in enumerate("xy")
                        ),
                    )
                    assert match["name"] == click["button"]
            else:
                assert client["end"]["outcome"] == "incomplete" and client.get("trace") == [
                    ["gateway_error"]
                ]
                assert not client["clicks"] and client["seen"] == [0]
        out.append(
            dict(
                layout=layout,
                file=key + ".jsonl",
                first=a["client"],
                stage="data:image/jpeg;base64," + b64encode(raw[1]).decode(),
                **{z["client"]: {k: z[k] for k in ("ok", "clicks", "end", "score")} for z in (a, b)},
            )
        )
    assert len(builds) == 1
    return {"start": "data:image/jpeg;base64," + b64encode(start).decode(), "cases": out}


def spoken_clicks():
    folder = data / "voice-clicks"
    meta = json.loads((folder / "manifest.json").read_text())
    assert meta["model"] == "doubao-seed-realtime-1.0"
    assert all(re.fullmatch(r"[a-f0-9]{64}", meta[k]) for k in ("binary", "aiff"))
    rows = []
    for record in meta["sequence"]:
        name = record["run"]
        assert re.fullmatch(r"(names|tools)-[abc]", name)
        receipt = (folder / (name + ".txt")).read_bytes()
        assert record["sha"] == sha256(receipt).hexdigest()
        text = receipt.decode()
        route = name.split("-")[0]
        assert text.startswith("Seed cloud route " + route + " ")
        assert "heard 请点击海岸，然后点击月亮。" in text and "PASS · live final transcript" in text
        assert "state 海岸 moon false steps 2" in text
        frames, audio = map(int, re.search(r"frames (\d+) audio (\d+)", text).groups())
        assert audio == 104932 and frames == (1 if route == "names" else 3)
        final = int(re.search(r"transcript (\d+) proposal", text).group(1))
        dispatch, one, two, total = map(
            int, re.search(r"dispatch (\d+) verified \[(\d+), (\d+)\] complete (\d+)", text).groups()
        )
        assert 0 < final <= dispatch <= one <= two <= total <= 2400
        assert [int(x) for x in re.findall(r"(?m)^(\d+) verified ", text)] == [one, two]
        rows.append(
            {
                "key": name,
                "route": route,
                "final": final,
                "dispatch": dispatch,
                "one": one,
                "two": two,
                "total": total,
            }
        )
    assert {r["key"] for r in rows} == {f"{mode}-{i}" for mode in ("names", "tools") for i in "abc"}
    assert len(rows) == 6
    return rows


results = {
    "clicks": spoken_clicks(),
    "web": web_trials(),
    "charts": charts(),
    "images": ["data:image/jpeg;base64," + b64encode(b).decode() for b in images],
    "suites": {s: paired(s) for s in ("stream", "qwen", "gemini", "poster")},
    "speech": {s: [voice(s + "-" + str(i)) for i in range(1, 5)] for s in ("primary", "manual", "fast")},
    "control": voice("control-1"),
    "fastControl": voice("fast-reverse"),
}
template = (root / "Research/report.html.in").read_text()
assert template.count("__MEASUREMENTS__") == 1
output = root / "dist/实测对比.html"
output.parent.mkdir(exist_ok=True)
output.write_text(template.replace("__MEASUREMENTS__", json.dumps(results, separators=(",", ":"))))
print(
    "PASS · paired requests, chart overlap, WebKit frames and clicks, poster hashes, speech receipts, spoken clicks and offline report"
)
