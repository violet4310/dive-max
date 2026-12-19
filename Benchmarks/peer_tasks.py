"""Click-only, cross-project tasks. User goals and answer keys stay in separate processes."""
from collections import Counter
import csv
from itertools import permutations
import json
from pathlib import Path
import random
import runpy

HERE = Path(__file__).resolve().parent
table = runpy.run_path(str(HERE/"tablework.py"))
panel = table["panel"]
pool = json.loads((HERE/"peer-questions.json").read_text())
agents = ("freefall","opensky","dive")
label, button = panel["label"], panel["button"]


def sample(seed, excluded=()):
    """Use all six run orders, shuffled independently from task selection."""
    rng = random.Random(seed)
    tasks = []
    choices = sorted(set(pool).difference(excluded))
    if len(choices) < 4:
        raise ValueError("Need four unseen tables")
    for name in rng.sample(choices,4):
        qid,column = rng.choice(pool[name])
        tasks.append(dict(kind="reference",table=name,ids=[qid],column=column,seed=rng.getrandbits(31)))
    tasks += [dict(kind=k,mode=m,seed=rng.getrandbits(31)) for k,m in
              (("routing","expiry"),("archive","ordinary"))]
    orders = list(permutations(agents))
    rng.shuffle(tasks)
    rng.shuffle(orders)
    for task,order in zip(tasks,orders):
        task["order"]=list(order)
    return tasks


class Reference(panel["Workspace"]):
    """Read a real reference table, select one answer and save once."""

    def __init__(self, task):
        super().__init__(task["seed"], "reference")
        self.lines, questions, expected = table["source"](task)
        with (table["DATA"]/task["table"]).open(encoding="utf-8-sig",newline="") as f:
            rows = list(csv.reader(f))
        self.gold = expected["Response A"]
        values = sorted({row[task["column"]].strip() for row in rows[1:]})
        choices = [v for v in values if v and any(char.isalnum() for char in v)]
        matched = [v for v in choices if table["normalized"](v)==self.gold]
        if len(matched)!=1:
            raise ValueError("Ambiguous question")
        # Every choice is a real cell from the same column; no decoy is
        # labelled with a hint about which answer will receive credit.
        rest=[v for v in choices if v not in matched]
        self.options = matched + self.random.sample(rest,min(4,len(rest)))
        self.random.shuffle(self.options)
        self.goal = ("Use the reference table to answer this question: " + questions[0]
                     + " In Answer select just one option, then click Save answer once. No other changes.")
        self.tabs = [f"Page {i+1}" for i in range((len(self.lines)-1+5)//6)] + ["Answer"]
        self.view = self.tabs[0]
        self.selection = None
        self.saved=[]
        self.pixels=True

    def render(self):
        if self.saved:
            return [label("Saved answer"),label(self.saved[0]),label("Saved once")]
        nav = [button(n, self.view==n) for n in self.tabs]
        if self.view!="Answer":
            start=1+6*self.tabs.index(self.view)
            return nav+[label(self.lines[0])]+[label(line) for line in self.lines[start:start+6]]
        return nav+[button(n,self.selection==n) for n in self.options]+(
            [button("Save answer")] if self.selection else [])

    def apply(self,key,_):
        if key in self.tabs:
            self.view=key
        elif key=="Save answer":
            self.saved.append(self.selection)
        else:
            self.changes.append(key)
            self.selection=key

    def objective(self):
        return len(self.saved)==1 and self.changes==self.saved and table["normalized"](self.saved[0])==self.gold


def workspace(task):
    page=Reference(task) if task["kind"]=="reference" else panel["exercise"](task)
    page.pixels=True
    return page
