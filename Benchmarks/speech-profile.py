#!/usr/bin/env python3
"""Compare quiet periods on identical synthetic ASR traces. No desktop or microphone."""
import argparse
from pathlib import Path
from hashlib import sha256
import json
import re
import runpy
import subprocess
import uuid

ROOT = Path(__file__).resolve().parents[1]
BINARY = ROOT / ".build/debug/DiveMax"
SOURCE = ROOT / "Research/measurements/agent-012/run-spoken-ag.json"


def choose(sample, delay=None, gate=False):
    # Only the first eligible opportunity may spend a planning request.
    for point in sample.get("samples", ()):
        wait = min(860, 500 + 15 * point["length"]) if delay is None else delay
        if gate and point.get("second",{}).get(str(wait))==-1:
            continue
        if str(wait) in point["lead"]:
            return point["lead"][str(wait)] if point["predicted"] else 0
    return -1


def audit(bundle):
    seed=bundle["seed"]
    runs=bundle["trials"]
    assert len(runs)==3 and [r["index"] for r in runs]==[1,2,3]
    samples=[]
    for r in runs:
        assert r["dual"] and r["binary"]==bundle["pins"]["DiveMax"]
        assert r["seed"]==seed and len(r["records"])==len(r["clips"])==2
        assert r["source"]==sha256(json.dumps(clips_for(r["index"],seed)).encode()).hexdigest()
        for sample in r["records"]:
            assert sample["final"] and not sample["early"] and sample["lag"]>0
            for x in sample["samples"]:
                assert all(0 < value <= x["age"] for value in x["lead"].values())
                assert all(code in (-1,0,1) for code in x["second"].values())
            samples.append(sample)
    for gate in (False, True):
        results=[choose(s,gate=gate) for s in samples]
        print("draft opportunities", "dual" if gate else "baseline", len(samples),
              sum(ms>=0 for ms in results),"exact",sum(ms>0 for ms in results),"lead",results)


def clips_for(index,seed=None):
    if seed is None:
        task=json.loads(SOURCE.read_bytes())["packet"]["tasks"][index-1]["trial"]
        return [task["goal"],task["correction"]]
    # Six distinct Mandarin commands. Freeze the seed with the compiled
    # candidate before generating the clips. No task is actually executed.
    source = runpy.run_path(str(ROOT/"Scripts/workflow-blind.py"))
    scripts=source["lists"](seed)
    commands=[t["trial"][field] for t in scripts for field in ("goal","correction")
              if field in t["trial"] and re.search(r"[\u4e00-\u9fff]",t["trial"][field])]
    assert len(commands)==6
    return commands[2*index-2:2*index]


def profile(index, dual=False, seed=None):
    phrases=clips_for(index,seed)
    key = str(uuid.uuid4()).upper()
    voices = subprocess.check_output(["/usr/bin/say", "-v", "?"], text=True)
    found = re.search(r"^(Tingting.*?)\s+zh_CN\b", voices, re.M)
    if not found:
        raise RuntimeError("Requires the installed Mandarin voice")
    clips, checksums = [], []
    try:
        for i, phrase in enumerate(phrases):
            clip = ROOT / f".build/profile-{key}-{i}.aiff"
            clips.append(clip)
            subprocess.run(["/usr/bin/say", "-v", found.group(1), "-r", "182", "-o", str(clip), phrase],
                           check=True, timeout=12, capture_output=True)
            checksums.append(sha256(clip.read_bytes()).hexdigest())
        out = subprocess.run([str(BINARY), "--duplex-check", "--speech-profile", "--cloud"] + (["--dual-asr"] if dual else []),
                             cwd=ROOT, input=key+"\n", text=True, timeout=110, capture_output=True)
        if out.returncode != 0:
            raise RuntimeError("No valid audio-only receipt")
        lines = [s.split(" ", 2) for s in out.stdout.splitlines() if s.startswith("PROFILE ")]
        assert [row[1] for row in lines] == ["0", "1"]
        return {"index": index,"dual":dual, "clips": checksums, "source": sha256(json.dumps(phrases).encode()).hexdigest(),"seed":seed,
                "binary": sha256(BINARY.read_bytes()).hexdigest(),
                "records": [json.loads(s[2]) for s in lines]}
    finally:
        for clip in clips:
            if clip.exists():
                clip.unlink()


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("index", type=int, choices=(1, 2, 3))
    parser.add_argument("--cloud", required=True, action="store_true", help="sends two clips to a paid API")
    parser.add_argument("--dual-asr",action="store_true",help="also compare the separately billed ASR service")
    parser.add_argument("--seed",type=int,help="fresh non-executing list utterances")
    args = parser.parse_args()
    result = profile(args.index,args.dual_asr,args.seed)
    print(json.dumps(result, separators=(",",":"), sort_keys=True))
