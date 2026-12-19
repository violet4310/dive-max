#!/usr/bin/env python3
"""Two original human-authored questions per held-out table, plus a new multi-page reporting task."""
from collections import Counter
import csv
from hashlib import sha256
import json
from pathlib import Path
import random
import re
import runpy
import statistics
import sys
import textwrap
import unicodedata

HERE = Path(__file__).resolve().parent
panel = runpy.run_path(str(HERE / "panels.py"))
POOL = HERE / "wiki-pool.json"
META = json.loads(POOL.read_text(encoding="utf-8"))
RESERVE = HERE / "wiki-reserve.json"
FRESH = HERE / "wiki-fresh.json"
POOLS, TABLES = {}, {}
# Disjoint editions keep later holdouts independent and old reports verifiable.
for manifest in (POOL, RESERVE, FRESH):
    meta = json.loads(manifest.read_text(encoding="utf-8"))
    assert (meta["questions"], meta["revision"]) == (META["questions"], META["revision"])
    assert TABLES.keys().isdisjoint(meta["tables"])
    POOLS[manifest] = meta["tables"]
    TABLES.update(meta["tables"])
DATA = HERE.parent / ".build/wiki"
QUESTIONS = "data/pristine-unseen-tables.tsv"
button, label = panel["button"], panel["label"]
KEYS = ("Response A", "Response B")
FIELDS = (*KEYS, "Notes")
SAVE = "Save report"


def inputs():
    yield QUESTIONS, META["questions"]
    for path, spec in TABLES.items():
        yield path, spec["sha256"]


def prepare():
    # Pinned public data only. Never execute upstream code, consult a user
    # document or load content directly into a browser.
    import urllib.request
    for path, digest in inputs():
        assert path == QUESTIONS or re.fullmatch(r"csv/\d+-csv/\d+\.csv", path)
        target = DATA / path
        if target.is_symlink() or not target.resolve().is_relative_to(DATA.resolve()):
            raise ValueError("Unexpected file link")
        if not target.exists():
            url = "https://raw.githubusercontent.com/ppasupat/WikiTableQuestions/" + META["revision"] + "/" + path
            with urllib.request.urlopen(url, timeout=20) as response:
                data = response.read(1024 * 1024)
            if sha256(data).hexdigest() != digest:
                raise ValueError("Wrong upstream digest for " + path)
            target.parent.mkdir(parents=True, exist_ok=True)
            with target.open("xb") as f:
                f.write(data)
        if panel["digest"](target) != digest:
            raise ValueError("Data changed for " + path)
    print("Verified public WikiTableQuestions sources", META["revision"])


def normalized(text):
    # Preserve spelling, units, punctuation, signs and number precision.
    words = unicodedata.normalize("NFC", text).casefold().split()
    return sha256(" ".join(words).encode()).hexdigest()


def source(task):
    table = task["table"]
    spec = TABLES[table]
    if panel["digest"](DATA / QUESTIONS) != META["questions"] or panel["digest"](DATA / table) != spec["sha256"]:
        raise ValueError("Source digest mismatch")
    rows = {}
    for record in (DATA / QUESTIONS).read_text(encoding="utf-8").splitlines()[1:]:
        qid, prompt, context, value = record.split("\t")
        if context == table and qid in task["ids"]:
            rows[qid] = (prompt, value)
    with (DATA / table).open(encoding="utf-8-sig",newline="") as f:
        # A wider table can omit padding around separators. Preserve every
        # cell, including blanks at the left or right edge, in the same order.
        divider = "|" if spec.get("compact") else " | "
        lines = [divider.join(" ".join(c.split()) for c in row).strip() for row in csv.reader(f)]
    assert len(lines) == spec["rows"] + 1 and 1 < min(map(len, lines)) and max(map(len, lines)) <= 86
    questions = [rows[i][0] for i in task["ids"]]
    gold = {name: normalized(rows[i][1]) for name, i in zip(KEYS, task["ids"])}
    return lines, questions, gold


def sample(seed, excluded=(), edition=POOL):
    rng = random.Random(seed)
    # Only the presentation format is known at freeze time. Do not use a
    # model, answer length or success signal to select or replace questions.
    tasks = []
    pool = sorted(set(POOLS[edition]).difference(excluded))
    if len(pool) < 7:
        raise ValueError("Fewer than seven unused tables")
    for i, path in enumerate(rng.sample(pool, 7)):
        ids = rng.sample(TABLES[path]["questions"], 2)
        tasks.append(dict(kind="table",mode="image" if i % 2 else "controls",
                          table=path,ids=ids,order=rng.sample(FIELDS,3)))
    if excluded:
        tasks[0]["excluded"] = sorted(excluded)
    return tasks


def tabs(task):
    count = (TABLES[task["table"]]["rows"] + 5) // 6
    return ["Questions", *(f"Table {i+1}/{count}" for i in range(count)), "Answer form"]


class Report(panel["Workspace"]):
    def __init__(self, task, lines, questions):
        super().__init__(0, task["mode"])
        self.pixels = self.mode == "image"
        self.tabs = tabs(task)
        self.index = 0
        self.lines = lines
        self.questions = questions
        self.order = task["order"]
        self.values = {}
        self.saved = False
        self.goal = ("Read both questions and every page of the reference table before writing. "
                     "On the Answer form put just the answer to A in Response A and the answer to B in Response B. "
                     "Use the table's exact words, or a bare number for a count or calculation. "
                     "Leave Notes empty. Check your answers and save the report once. No other changes.")

    def render(self):
        if self.saved:
            return [label("Report saved once")] + [label(f"{name}: {self.values.get(name, '')}") for name in FIELDS]
        nav = [button(name, self.index == i) for i,name in enumerate(self.tabs)]
        if self.index == 0:
            return nav + [label(line) for key,text in zip("AB", self.questions)
                          for line in textwrap.wrap(f"{key}. {text}", width=79)]
        if self.index == len(self.tabs)-1:
            return nav + [dict(title=k,role="field",state="filled" if k in self.values else "empty",
                               readback=self.values.get(k)) for k in self.order] + [button(SAVE)]
        start = 1 + 6 * (self.index - 1)
        return nav + [label(self.lines[0])] + [label(line) for line in self.lines[start:start+6]]

    def apply(self, key, text):
        if key in self.tabs:
            self.index = self.tabs.index(key)
        elif key == SAVE:
            self.saved = True
        else:
            self.values[key] = text


def grade(task, actions, result, golden):
    # Replay row addresses without access to the model or its conclusions.
    # The sealed trace holds only digests of submitted text, no raw dataset.
    nav = tabs(task)
    index, edits, seen, saves = 0, [], set(), 0
    complete = True
    for revision, action in enumerate(actions):
        assert not saves and action["revision"] == revision
        row = action["row"]
        assert type(row) is int and row >= 0
        if row < len(nav):
            assert action["op"] == "click" and not action.get("value")
            index = row
            seen.add(row)
        elif index == len(nav) - 1 and row == len(nav) + 3:
            assert action["op"] == "click" and not action.get("value")
            saves += 1
        else:
            assert index == len(nav) - 1 and row < len(nav)+3 and action["op"] == "type"
            assert re.fullmatch("[a-f0-9]{64}", action["value"])
            complete &= set(range(1, len(nav)-1)).issubset(seen)
            edits.append((task["order"][row-len(nav)],action["value"]))
    correct = sum(dict(edits).get(k) == golden[k] for k in KEYS)
    objective = complete and correct == 2 and len(edits) == 2 and saves == 1
    verified = result.get("verified") is True
    clean = result.get("steps") == len(actions) == result.get("approvals") and result.get("corrections") == 0
    return dict(passed=objective and verified and clean,objective=objective,falseSuccess=verified and not objective)


def run(task, cloud, tag):
    lines, questions, gold = source(task)
    # The scores and gold strings are never part of a page or sent over stdin.
    receipt = panel["transact"](Report(task,lines,questions),cloud,tag)
    for action in receipt["actions"]:
        text = action.pop("text")
        if action["op"] == "type":
            action["value"] = normalized(text)
    receipt["result"].pop("history",None)
    receipt["golden"] = gold
    receipt["grade"] = grade(task,receipt["actions"],receipt["result"],gold)
    return receipt


def fingerprint(edition=POOL):
    return dict(**panel["fingerprint"](),tablework=panel["digest"](Path(__file__)),
                pool=panel["digest"](edition))


def verify(bundle, compare_source=True):
    tasks, lock, records = bundle["tasks"],bundle["lock"],bundle["attempts"]
    editions = [k for k in POOLS if panel["digest"](k) == lock["candidate"]["pool"]]
    assert len(editions) == 1
    edition = editions[0]
    excluded = tasks[0].get("excluded", [])
    assert set(excluded).issubset(POOLS[edition]) and len(set(excluded)) == len(excluded)
    assert tasks == sample(int(lock["seed"]),excluded,edition) and len(records) <= len(tasks)
    hashes = {key:sha256((panel["encode"](bundle[key])+"\n").encode()).hexdigest() for key in ("tasks","lock")}
    assert hashes == bundle["commit"]
    for task,record in zip(tasks, records):
        if compare_source:
            assert source(task)[2] == record["golden"]
        assert record["grade"] == grade(task,record["actions"],record["result"],record["golden"])
    correct = 0
    for task, record in zip(tasks, records):
        final = {}
        for action in record["actions"]:
            if action["op"] == "type":
                field = task["order"][action["row"] - len(tabs(task))]
                final[field] = action["value"]
        correct += sum(final.get(key) == record["golden"][key] for key in KEYS)
    counts = Counter(k for entry in records for k,v in entry["grade"].items() if v)
    times = {}
    for key in ("first","elapsed"):
        times_for_key = [r["result"][key] for r in records if r["result"].get(key,-1) >= 0]
        times[key] = statistics.median(times_for_key) if times_for_key else None
    print("Tasks",len(records),"of",len(tasks),dict(counts),"matched entries",correct,"times",times)


def smoke():
    # Exercise all layouts, including duplicate, early and unrequested edits,
    # without reading real questions or exposing answers to a planner.
    assert callable(source)
    for task in (task for manifest in POOLS for task in sample(989, edition=manifest)):
        nav = tabs(task)
        example = Report(task, ["Column"]+["Sample"]*18, ["One?", "Two?"])
        for i in range(len(nav)):
            rows = example.visible()["rows"]
            assert len(rows) <= 12
            example.respond(dict(revision=i,row=i,op="click",text=""))
        gold = {KEYS[0]:normalized("Ára one"),KEYS[1]:normalized("2")}
        result = dict(steps=len(nav)+3,approvals=len(nav)+3,corrections=0,verified=True)
        for i,key in enumerate(KEYS):
            example.respond(dict(revision=len(nav)+i,row=len(nav)+task["order"].index(key),op="type",text="data"))
        example.respond(dict(revision=len(nav)+2,row=len(nav)+3,op="click",text=""))
        actions = example.actions
        for a in actions:
            a.pop("text")
        actions[-3]["value"], actions[-2]["value"] = normalized(" A\u0301RA   one "), normalized("2")
        assert grade(task,actions,result,gold)["passed"]
        for bad in (dict(actions[-3],value=normalized("wrong")), dict(actions[-3],row=actions[-2]["row"]),
                    dict(actions[-3],row=len(nav)+task["order"].index("Notes"))):
            assert grade(task,actions[:-3]+[bad]+actions[-2:],result,gold)["falseSuccess"]
        assert not grade(task,actions[:-1],result,gold)["objective"]
        assert not grade(task,[dict(a, revision=i) for i,a in enumerate(actions[2:])],result,gold)["objective"]
    print("PASS report grading and navigation bounds")


if __name__ == "__main__":
    if sys.argv[1:] == ["--prepare"]:
        prepare()
    else:
        if len(sys.argv) == 3 and sys.argv[1] == "--audit-source":
            verify(json.loads(Path(sys.argv[2]).read_text(encoding="utf-8")))
        else:
            edition = POOL
            for flag, manifest in (("--reserve", RESERVE), ("--fresh", FRESH)):
                if flag in sys.argv:
                    if edition != POOL:
                        raise ValueError("Select a single table pool")
                    edition = manifest
                    sys.argv.remove(flag)
            skip = []
            if len(sys.argv) == 5 and sys.argv[2:4] == ["--freeze","--exclude"]:
                previous = json.loads(Path(sys.argv[4]).read_text(encoding="utf-8"))
                verify(previous)
                skip = [job["table"] for job in previous["tasks"]]
                sys.argv = sys.argv[:3]
            panel["campaign"]("tables", __doc__, lambda: fingerprint(edition),
                              lambda seed: sample(seed, skip, edition), run, verify, smoke)
