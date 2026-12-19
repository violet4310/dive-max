#!/usr/bin/env python3
"""Matched spoken revisions on a previously unused scientific dataset."""
import argparse
import csv
from datetime import datetime
from decimal import Decimal
from hashlib import sha256
import io
import json
from pathlib import Path
import random
import re
import runpy
import secrets
import statistics
from urllib.request import urlopen

HERE = Path(__file__).resolve().parent
ROOT = HERE.parent
S = runpy.run_path(str(ROOT/"Scripts/workflow-blind.py"))
C = runpy.run_path(str(HERE/"checklists.py"))
store, digest, now, encode = (S[k] for k in ("store", "digest", "now", "encode"))
check = C["check"]
REV = "8957207b78d6ccd1b4654a9dd9c9041b657478ab"
SOURCE = "https://raw.githubusercontent.com/allisonhorst/palmerpenguins/"+REV+"/inst/extdata/penguins.csv"
SHA = "f204db2c753b0937caac3cb35258562c14f073e4bbc76be24b4c51ce22767a93"
POOL = HERE/"observations.json"
CLIENTS = {"baseline": ROOT/".build/baseline/DiveMax", "candidate": S["BINARY"]}
KINDS = ("adjacent", "reference", "difference", "ordinal")
METERS = runpy.run_path(str(HERE/"meters.py"))


def profile(meters):
    if meters:
        return METERS["POOL"], METERS["SOURCE"], METERS["SHA"], METERS["KINDS"]
    return POOL, SOURCE, SHA, KINDS


def clients(meters):
    # Keep the earlier baseline intact for replay. Both participants in
    # the new wave need an action timestamp at correction onset.
    if meters:
        return dict(CLIENTS, baseline=ROOT/".build/control/DiveMax")
    return CLIENTS


def extract(data):
    check(sha256(data).hexdigest() == SHA, "Unknown public observations file")
    rows = list(csv.DictReader(io.StringIO(data.decode())))
    fields = ("bill_length_mm", "bill_depth_mm", "flipper_length_mm", "body_mass_g")
    # Source row numbers identify individual observations. Preserve decimal
    # spellings to avoid losing tenths during comparisons or display.
    values = [[i]+[row[k] for k in fields] for i,row in enumerate(rows, 1)
              if all(row[k] != "NA" for k in fields)]
    check(len(rows) == 344 and len(values) == 342, "Unexpected population")
    return dict(source=SOURCE, sha256=SHA, fields=["source_row"]+list(fields), values=values)


def draw_one(rng, kind, pool, view):
    # Six independent rows, without replacement across the four pairs.
    # Reject ties in the sampled quantities before either client can run.
    for _ in range(5000):
        rows = rng.sample(pool, 6)
        axes = list(zip(*rows))
        length, depth, wing, mass = [[Decimal(x) for x in axis] for axis in axes[1:]]
        if any(len(set(xs)) != 6 for xs in (length, depth, wing, mass)):
            continue
        n = range(6)
        first, pending = max(n, key=wing.__getitem__), min(n, key=length.__getitem__)
        if first == pending:
            continue
        if kind == "adjacent":
            pivot = min(n, key=mass.__getitem__)
            if pivot in (0, 5):
                continue
            wanted = {pivot-1, pivot+1}
        elif kind == "reference":
            eligible = [i for i in n if mass[i] < mass[first]]
            if not 2 <= len(eligible) <= 4:
                continue
            wanted = {first, max(eligible, key=length.__getitem__)}
        elif kind == "difference":
            gaps = [a-b for a,b in zip(length, depth)]
            if len(set(gaps)) != 6:
                continue
            wanted = set(sorted(n, key=gaps.__getitem__)[:2])
        elif kind == "ordinal":
            order = sorted(n, key=mass.__getitem__)
            wanted = {order[1], order[3]}
        else:
            raise ValueError("Unknown comparison")
        # The initial request must still have two real operations available.
        free = [i for i in n if i not in (first, pending)]
        if not any(i in wanted for i in free):
            continue
        selected = [rng.choice([i for i in free if (i in wanted) == on]) for on in (True, False)]
        break
    else:
        raise ValueError("No eligible observation group")
    for row in rows:
        pool.remove(row)
    labels = [f"样本 {i} · 嘴长 {a}mm · 嘴高 {b}mm · 翅长 {c}mm · 体重 {d}g" for i,a,b,c,d in rows]
    opening = "先勾翅长最大的样本，然后再勾嘴长最小的样本，最后切到已完成。"
    correction = {
        "adjacent": "改一下，找到体重最轻的样本。按屏幕上的顺序，只选它紧挨着的上一条和下一条。它自己不选。",
        "reference": "改主意了，刚才勾上的那个保留。再从体重比它轻的样本里选嘴最长的一个。只勾这两个。",
        "difference": "计划有变，每一行用嘴长减去嘴高。只给差值最小的两个样本打勾。",
        "ordinal": "重新选，按体重从轻到重排名，只勾排在第二和第四的两个样本。",
    }[kind] + ("最后只看待办。" if view == "Active" else "最后只看已完成的。")
    task = S["board"](kind, labels, {labels[i] for i in selected}, {labels[i] for i in wanted},
                      view, opening, pixels=True, update=correction, first=labels[first])
    return dict(task, spoken=True, captureQueue=True, offscreen=True)


def draw(seed, meters=False):
    pool, source, fingerprint, kinds = profile(meters)
    meta = read(pool)
    check(meta["source"] == source and meta["sha256"] == fingerprint
          and len(meta["values"]) == (274 if meters else 342), "Source changed")
    rng = random.Random(int(seed))
    order = list(kinds)
    rng.shuffle(order)
    clients = list(CLIENTS)
    rng.shuffle(clients)
    views = ["Active", "Completed"]*2
    rng.shuffle(views)
    def task(i, kind):
        args = rng, kind, meta["values"], views[i]
        return METERS["draw_one"](*args, S["board"]) if meters else draw_one(*args)
    return [dict(task=task(i,kind),
                 order=clients[::(-1 if i in (1,2) else 1)]) for i,kind in enumerate(order)]


def read(path):
    return json.loads(path.read_bytes())


def commit(value):
    return sha256(encode(value).encode()).hexdigest()


def pins(meters=False):
    pair = {key: digest(exe) for key,exe in clients(meters).items()}
    check(len(set(pair.values())) == 2, "Identical clients")
    return dict(apps=pair, pool=digest(profile(meters)[0]), settings=S["fingerprint"](), asr="dual")


def clips(folder, i):
    return [folder / f"spoken-{i}-{j}.aiff" for j in range(2)]


def freeze(folder, meters=False):
    candidate = pins(meters)
    lock = dict(candidate=candidate, at=now(), seed=str(secrets.randbits(128)))
    if meters:
        lock.update(meters=True, secondary="at-onset")
    prepare(folder,lock)


def prepare(folder,lock):
    # Keep the initial seed if a presentation preflight fails before
    # scoring. A previously used directory can never be overwritten.
    folder.mkdir(mode=0o700)
    store(folder/"candidate.json",lock["candidate"])
    schedule = draw(lock["seed"], lock.get("meters",False))
    store(folder/"schedule.json", dict(lock=lock, schedule=schedule, commitment=commit([lock,schedule])))
    # Prepare every utterance and initial frame before spending any quota.
    prepared = []
    for i, pair in enumerate(schedule):
        task = pair["task"]
        trial = task["trial"]
        with C["page_for"](S["browser_trial"](dict(goal="",initial=trial["initial"]))) as page:
            initial = page.frames[0]
        audio = clips(folder,i)
        S["synthesize"]((trial["goal"],trial["correction"]),audio)
        prepared.append(dict(initial=initial, audio=list(map(digest,audio))))
    key = commit([lock,schedule,prepared])
    store(folder/"prepared.json", dict(prepared=prepared, sealed=key))
    print("Frozen", len(prepared),"pairs", key)


def verify(bundle, *, partial=False, replay=False):
    lock, schedule, prepared = (bundle[k] for k in ("lock","schedule","prepared"))
    candidate = lock["candidate"]
    meters = lock.get("meters",False)
    check(type(meters) is bool and (lock.get("secondary") == "at-onset") == meters,
          "Wrong secondary scoring definition")
    check(candidate["pool"] == digest(profile(meters)[0]) and candidate["asr"] == "dual"
          and set(candidate["apps"]) == set(CLIENTS) and len(set(candidate["apps"].values())) == 2
          and candidate["apps"]["candidate"] == candidate["settings"]["binary"], "Wrong settings")
    check(bundle["commitment"] == commit([lock,schedule]) and schedule == draw(lock["seed"], meters), "Changed task draw")
    check(bundle["sealed"] == commit([lock,schedule,prepared]) and len(prepared) == len(schedule)
          and all(len(p["audio"]) == 2 and all(re.fullmatch("[a-f0-9]{64}",s) for s in [p["initial"],*p["audio"]])
                  for p in prepared), "Changed stimuli")
    receipts = bundle["receipts"]
    expected = 2*len(schedule)
    check(len(receipts) <= expected if partial else len(receipts) == expected, "Incomplete trial log")
    previous = datetime.fromisoformat(lock["at"])
    for j, item in enumerate(receipts):
        pair, setup = schedule[j//2], prepared[j//2]
        task = pair["task"]
        start, result = item["start"], item["result"]
        check(previous <= datetime.fromisoformat(start["at"]) <= datetime.fromisoformat(item["at"]), "Trial overlap")
        previous = datetime.fromisoformat(item["at"])
        check(item["client"] == pair["order"][j%2] and start["id"] == item["id"] == task["id"]
              and item["audio"] == setup["audio"], "Wrong participant, task or audio")
        check(bool(result) != bool(item["issue"]) and S["grade"](task,result) == item["score"], "Wrong outcome")
        if meters:
            check(item["onset"] == S["grade"](task,result,at_onset=True), "Wrong onset grade")
        if result:
            v = result["voice"]
            if meters:
                check(isinstance(v.get("activeAtCorrection"),bool) and type(v.get("captureVeto")) is int,
                      "Missing onset timing")
            check(v["captureQueue"] and v["dualASR"] and not v.get("injected") and result["pixels"]
                  and result["observations"][0] == setup["initial"] and S["browser_trace"](task,result),
                  "Observation, speech or browser witness changed")
            if replay:
                S["replay_browser"](task,result)


def collect(folder, *, complete=False):
    bundle = {**read(folder/"schedule.json"), **read(folder/"prepared.json")}
    bundle["receipts"] = [read(p) for p in sorted(folder.glob("trial-*.json"))]
    verify(bundle, partial=not complete)
    return bundle


def advance(folder):
    bundle = collect(folder)
    k = len(bundle["receipts"])
    meters = bundle["lock"].get("meters",False)
    check(k < 2*len(bundle["schedule"]) and pins(meters) == bundle["lock"]["candidate"], "Run finished or client changed")
    pair = bundle["schedule"][k//2]
    client = pair["order"][k%2]
    data = [p.read_bytes() for p in clips(folder,k//2)]
    fingerprints = [sha256(d).hexdigest() for d in data]
    check(fingerprints == bundle["prepared"][k//2]["audio"], "Source audio changed")
    print("Running", k+1, client, flush=True)
    S["run"](folder, k+1, pair["task"], dual=True, client=clients(meters)[client], clips=data)
    entry = dict(read(folder/f"{k+1:02}.json"), client=client,
                 start=read(folder/f"{k+1:02}.started"), audio=fingerprints)
    if meters:
        entry["onset"] = S["grade"](pair["task"],entry["result"],at_onset=True)
    store(folder/f"trial-{k+1:02}.json",entry)
    check(pins(meters) == bundle["lock"]["candidate"],"Candidate changed during trial")
    verify(dict(bundle,receipts=[*bundle["receipts"],entry]),partial=True)


def page_match(task, receipt):
    # The original strict grade also asks whether the old task was still
    # active when the interruption callback ran. Keep that frozen result.
    # Separately ask what a user can actually see, including hidden rows.
    result = receipt["result"]
    state = result.get("state", {})
    view = task["oracle"]["view"]
    checked = set(task["oracle"]["final"])
    rows = task["trial"]["initial"]["rows"]
    shown = [name for name in rows if view == "All" or (name in checked) == (view == "Completed")]
    return (state.get("rows") == [[name,name in checked] for name in rows]
            and state.get("shown") == shown and state.get("filter") == view)


def stats(bundle):
    for client in CLIENTS:
        runs = [r for r in bundle["receipts"] if r["client"] == client]
        cancels = []
        for item in runs:
            voice = item["result"].get("voice",{})
            if len(voice.get("speechStart",[])) == 2 and voice.get("interrupted",-1) >= voice["speechStart"][1]:
                cancels.append(voice["interrupted"] - voice["speechStart"][1])
        matches = [page_match(pair["task"],entry)
                   for pair,idx in zip(bundle["schedule"],range(0,len(bundle["receipts"]),2))
                   for entry in bundle["receipts"][idx:idx+2] if entry["client"] == client]
        print(client,"pages",sum(matches),"out of",len(runs),"frozen", {k:sum(r["score"][k] for r in runs)
              for k in ("objective","verified","falseSuccess","passed")},
              "cancels", len(cancels), statistics.median(cancels) if cancels else None)
        if bundle["lock"].get("meters"):
            print(client,"onset", {k:sum(r["onset"][k] for r in runs)
                  for k in ("objective","verified","falseSuccess","passed")})


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("name")
    parser.add_argument("--meters", action="store_true",
                        help="Use the new sensor dataset for --source or --freeze")
    operation = parser.add_mutually_exclusive_group(required=True)
    for op in ("source", "freeze", "next", "report", "replay"):
        operation.add_argument("--"+op,action="store_true")
    args = parser.parse_args()
    if args.meters and not (args.source or args.freeze):
        parser.error("The sample is already frozen. Omit --meters")
    if args.source:
        pool, source, _, _ = profile(args.meters)
        read_source = METERS["extract"] if args.meters else extract
        with urlopen(source, timeout=45) as response:
            check(read_source(response.read(17000000)) == read(pool), "Mismatch with public source")
        print("Verified", source)
        return
    if args.replay:
        bundle = read(Path(args.name))
        verify(bundle,replay=True)
        return stats(bundle)
    check(re.fullmatch("[a-z0-9-]{1,36}", args.name), "Choose a trial name")
    folder = ROOT/".build"/("voice-pairs-"+args.name)
    if args.freeze:
        return freeze(folder,args.meters)
    if args.next:
        return advance(folder)
    bundle = collect(folder,complete=True)
    store(folder/"report.json",bundle)
    stats(bundle)


if __name__ == "__main__":
    main()
