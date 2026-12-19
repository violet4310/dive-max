#!/usr/bin/env python3
"""Freeze the candidate before sampling. Run 1–3 paired input/grade trials per invocation."""
import argparse
from collections import Counter
from datetime import datetime, timezone
from hashlib import sha256
import json
import os
import plistlib
from pathlib import Path
import random
import re
import secrets
import statistics
import subprocess
import time
import uuid

ROOT = Path(__file__).resolve().parents[1]
BINARY = ROOT / ".build/debug/DiveMax"
ENVIRONMENTS = ("read-table", "simple-algebra", "multi-layouts", "enter-text-2",
                "click-checkboxes-soft", "read-table-2", "simple-arithmetic", "find-word", "click-checkboxes")


def encode(value):
    return json.dumps(value, ensure_ascii=False, sort_keys=True, separators=(",", ":"))


def now():
    return datetime.now(timezone.utc).isoformat()


def store(path, value):
    # Never overwrite a failed or partial run with a better outcome.
    with path.open("x", encoding="utf-8") as output:
        output.write(encode(value) + "\n")


def digest(path):
    return sha256(path.read_bytes()).hexdigest()


def fingerprint():
    files = sorted((ROOT / "Sources/DiveMax").glob("*.swift"))
    files += [ROOT / "Package.swift", Path(__file__).resolve()]
    # The browser broker and grading code are part of the experiment.
    files += sorted((ROOT / "Benchmarks").glob("*.py"))
    files.append(RECORDS)
    files.extend(ROOT/"Research"/"measurements"/"agent-012"/("run-web-records-"+name+".json")
                 for name in ("az","bc"))
    source = sha256()
    for path in files:
        source.update(path.name.encode() + b"\0" + bytes.fromhex(digest(path)))
    return dict(source=source.hexdigest(), binary=digest(BINARY),
                model=os.environ.get("DIVE_CLOUD_MODEL", "auto"))


def board(name, rows, initial, final, view, goal, *, pixels=False, update=None, first=None):
    completed = sorted(rows.index(row) for row in initial)
    trial = dict(initial=dict(rows=rows, completed=completed), goal=goal)
    if update:
        trial.update(afterSteps=1, correction=update)
    # This part stays in the grading process. The model never receives an
    # expected state, intended action count or an upstream scoring function.
    return dict(id=name, pixels=pixels, trial=trial,
                oracle=dict(view=view, final=sorted(final), first=first))


def generate(seed):
    rng = random.Random(seed)
    tasks = []
    for i, name in enumerate(ENVIRONMENTS):
        trial = dict(initial=dict(rows=[], completed=[], environment=name,
                                  seed=rng.randrange(10000, 2**31)), goal="")
        tasks.append(dict(id=name, pixels=i % 3 == 2, trial=trial))
    ports = rng.sample(["行云", "鸢尾", "雪岭", "湖畔", "白鹭", "西河", "南星", "东谷"], 4)
    goods = rng.sample(["泵体", "接头", "线缆", "滤芯", "阀门", "传感器"], 3)
    a, b, c, d = ports
    p, q, r = goods
    rows = [f"{site}／{item}" for site in [a, b] for item in goods]
    rng.shuffle(rows)
    initial = {f"{a}／{q}", f"{b}／{p}", f"{b}／{r}"}
    final = {f"{a}／{p}", f"{a}／{r}", f"{b}／{r}"}
    tasks.append(board("receiving", rows, initial, final, "Active",
                       f"盘点到货，{a}除了{q}都收齐了，没收齐的取消勾选。{b}只把{p}改回未完成，"
                       "其余别动。最后只显示还欠货的条目。"))
    times = rng.sample(range(8, 19), 6)
    labels = [f"{hour:02d}:{rng.choice(['00', '15', '30', '45'])} · {ports[i % 4]}验收" for i, hour in enumerate(times)]
    ordered = sorted(labels)
    initial = {ordered[2], ordered[4]}
    final = set(ordered[:3])
    tasks.append(board("calendar", labels, initial, final, "Completed",
                       f"按预约时间重新整理验收清单。{ordered[3][:5]}之前的全部标为完成，从这个时刻起的都应为待办。"
                       "最后单独查看已完成的预约。", pixels=True))
    amounts = rng.sample(range(15, 160), 6)
    labels = [f"报销 {i} · ¥{value}" for i, value in zip("甲乙丙丁戊己", amounts)]
    ranked = [label for _, label in sorted(zip(amounts, labels))]
    tasks.append(board("expenses", labels, {ranked[1], ranked[3], ranked[5]}, {ranked[3], ranked[4], ranked[5]}, "All",
                       "金额最高的两张报销单标成已完成，金额最低的两张退回待办，中间两张保留现状。停留在全部视图。"))
    refs = rng.sample(range(200, 800), 6)
    labels = [f"{x} | {ports[i % 3]} / {goods[i % 2]}" for i, x in enumerate(refs)]
    rng.shuffle(labels)
    tasks.append(board("relative", labels, {labels[0], labels[2], labels[5]}, {labels[1], labels[2], labels[3]}, "Active",
                       f"在当前顺序下，把编号 {labels[2][:3]} 紧挨着的上一条和下一条都勾上。"
                       "首尾两条取消勾选，其他保持原样。只看还在排队的条目。"))
    labels = [f"{company} · {doc}" for company in [c, d] for doc in ["校对", "排版", "归档"]]
    first = labels[0]
    initial = {labels[2], labels[4]}
    final = {first, labels[5]}
    rng.shuffle(labels)
    tasks.append(board("handover", labels, initial, final, "Completed",
                       f"先把{c}的校对勾上，再把两家的排版都勾上，然后只看待办。",
                       update=f"计划变了。刚才勾上的那条保留，另外只把{d}的归档标成完成。"
                              "其余全部恢复待办，最后只显示已完成的。", first=first))
    labels = [f"{code} / {slot}" for code in rng.sample(["Lima", "Kyoto", "Dakar", "Rome", "Oslo"], 3)
              for slot in ["Inbound", "Outbound"]]
    first, keep = labels[0], labels[3]
    initial = {labels[1], keep, labels[4]}
    rng.shuffle(labels)
    tasks.append(board("reroute", labels, initial, {keep}, "Active",
                       f"First mark {first} complete. Then mark all other inbound tasks complete and show completed tasks.",
                       update=f"Change of plan. Undo that first change. Leave only {keep} completed. "
                              "Return every other entry to pending and show only pending entries.",
                       pixels=True, first=first))
    rng.shuffle(tasks)
    return tasks


def transfer(seed):
    # No fixed answers. Each challenge uses its upstream generator, instruction
    # and end-of-episode reward in a new process. Date pickers, trees and tabs
    # contain legitimate repeated interaction with the same element.
    names = ("click-tab-2-hard", "click-collapsible-2", "search-engine", "navigate-tree",
             "count-shape", "multi-orderings", "click-button-sequence", "use-spinner",
             "book-flight", "choose-date")
    return webpages(seed, names)


def challenge(seed):
    # Additional, independently generated upstream tasks. Exercise names
    # are visible to the evaluator only. The agent gets the original prompt.
    names = ("daily-calendar", "order-food", "phone-book", "form-sequence-2", "text-transform",
             "use-autocomplete", "click-menu-2", "guess-number", "ascending-numbers",
             "find-greatest", "visual-addition", "grid-coordinate")
    return webpages(seed, names)


def holdout(seed):
    # A separate set of upstream task families. Keep the order random.
    # Icons and editor resources are pinned in the offline web package.
    names = ("email-inbox-important", "click-dialog-2", "number-checkboxes",
             "click-shades", "social-media-some", "text-editor", "choose-list",
             "click-shape", "click-scroll-list", "enter-time", "click-option", "click-pie")
    return webpages(seed, names)


def lists(seed):
    return [item for item in generate(seed) if "oracle" in item]


def spoken(seed):
    """Use independent recordings instead of sending either goal as text."""
    rng = random.Random(seed)
    tasks = []
    cities = rng.sample(["北京", "上海", "广州", "重庆", "杭州", "苏州", "南京", "青岛", "天津", "武汉"], 6)
    a, b = cities[:2]
    lines = [f"{place} · {job}" for place in (a, b) for job in ("清洁", "维修", "检查")]
    first, old, keep = lines[0], lines[1], lines[5]
    rng.shuffle(lines)
    tasks.append(board("dispatch", lines, {old}, {first, keep}, "Completed",
                       f"先勾上{a}的清洁，再把两地的维修都勾上，最后显示待办。",
                       update=f"计划变了，刚才勾上的保留，另外只把{b}的检查标为完成，其余取消勾选，最后只看已完成的。",
                       pixels=True, first=first))
    lines = [f"{place}快递" for place in cities]
    first, old, keep = rng.sample(lines, 3)
    tasks.append(board("delivery", lines, {old, keep}, {keep}, "Active",
                       f"先把{first}标为完成，接下来标记好所有快递，最后只看已完成的。",
                       update=f"改一下，撤销刚才那一步，只保留{keep}已完成，其他全部改成待办，最后只看待办的。",
                       pixels=True, first=first))
    prices = rng.sample(range(11, 98), 6)
    lines = [f"{place} · {price}元" for place, price in zip(cities, prices)]
    ascending = [label for _, label in sorted(zip(prices, lines))]
    first, old = ascending[-1], ascending[-2]
    tasks.append(board("invoices", lines, {old}, {first, *ascending[:2]}, "Completed",
                       "请先勾上金额最高的一笔，再把所有账单都勾上，最后只显示待办的。",
                       update="改主意了，保留刚才勾选的那一笔，另加金额最低的两笔，剩下的都取消勾选，最后只显示已完成的。",
                       pixels=True, first=first))
    rng.shuffle(tasks)
    for task in tasks:
        task["spoken"] = True
    return tasks


RECORDS = ROOT / "Benchmarks/records.json"
RECORDS_SHA = "4da1046cf48f49dee3e45d739eb2df282cfb18178b8e78927da475550efe727c"


def records(seed):
    """Sample real records only after freezing the executable, source data and grader."""
    if digest(RECORDS) != RECORDS_SHA:
        raise ValueError("Changed public sources")
    data = json.loads(RECORDS.read_text(encoding="utf-8"))
    rng = random.Random(seed)
    tasks = []

    def append(name, labels, first, wanted, prompt, correction, view):
        # A correction must include both preserved and changed state. The
        # initial choices and final answer never cross into the task prompt.
        initial = {rng.choice([i for i in sorted(wanted) if i != first]),
                   rng.choice([i for i in range(6) if i not in wanted and i != first])}
        task = board(name, labels, {labels[i] for i in initial}, {labels[i] for i in wanted}, view,
                     prompt, pixels=True, update=correction, first=labels[first])
        task.update(spoken=True, captureQueue=True)
        tasks.append(task)

    # No tie breaking by list order. The unrestricted top choice must not
    # also satisfy the revised weight limit.
    while True:
        cars = rng.sample(data["cars"]["rows"], 6)
        eligible = [i for i, row in enumerate(cars) if row[2] <= 3000]
        if (3 <= len(eligible) <= 4 and max(cars, key=lambda row: row[1])[2] > 3000
                and all(len({row[j] for row in cars}) == 6 for j in (1, 2))):
            break
    append("weight-cut", [f"车号 {line} · 马力 {power} · 车重 {mass}" for line, power, mass in cars],
           max(range(6), key=lambda i: cars[i][2]),
           set(sorted(eligible, key=lambda i: cars[i][1])[-2:]),
           "先勾上最重的那辆车，再把其他车也都勾上，最后只看待办。",
           "改一下，车重超过三千的都不要。在剩下的车里只勾上马力最大的两辆，其他都不勾。最后只看已完成的。",
           "Completed")

    days = data["bikes"]["rows"]
    while True:
        sample = rng.sample(days, 6)
        if (all(len({row[j] for row in sample}) == 6 for j in (2, 3))
                and max(sample, key=lambda row: row[2]) != min(sample, key=lambda row: row[3])):
            break
    high = max(range(6), key=lambda i: sample[i][2])
    others = [i for i in range(6) if i != high]
    wanted = set(sorted(others, key=lambda i: sample[i][3])[:2]) | {high}
    append("rental-mix", [f"{day} · 临时 {walk} · 注册 {regular}" for day, _, walk, regular in sample],
           high, wanted, "先勾上临时租车次数最多的那一天，再把所有日期都勾上，最后只看已完成的。",
           "计划变了，刚才勾上的那天保留。再从其余五天里选出注册租车次数最少的两天。只勾这三天，最后只看待办。",
           "Active")

    # Separate dates for the group comparison. The extreme value picked
    # initially has to be undone when the requested statistic changes.
    unused = [d for d in days if d not in sample]
    while True:
        dates = rng.sample(unused, 6)
        totals = [a+b for _, _, a, b in dates]
        if 2 <= sum(r[1] for r in dates) <= 4 and len(set(totals)) == 6:
            break
    labels = [f"{d[0]} · {'工作日' if d[1] else '休息日'} · 总量 {n}" for d,n in zip(dates,totals)]
    minima = {min((i for i,v in enumerate(dates) if v[1] == group), key=totals.__getitem__) for group in (0, 1)}
    append("daily-groups", labels, totals.index(max(totals)), minima,
           "先勾上租车总量最高的那一天，然后把所有日期都标为已完成。",
           "重新选，工作日和休息日各挑租车总量最低的一天。只勾这两天，其余都取消勾选，最后只显示已完成的。",
           "Completed")
    rng.shuffle(tasks)
    return tasks


def web_records(seed):
    return [dict(t, offscreen=True) for t in records(seed)]


def transfer_records(seed):
    """New criteria and phrasing, disjoint from both earlier speech draws."""
    # Exclude source rows by their original id, even if the displayed
    # attributes or the question about the record were different.
    prior = set()
    for name in ("az","bc"):
        file = ROOT/"Research"/"measurements"/"agent-012"/("run-web-records-"+name+".json")
        for t in json.loads(file.read_bytes())["packet"]["tasks"]:
            prior.update(label.split(" · ")[0] for label in t["trial"]["initial"]["rows"])
    if digest(RECORDS) != RECORDS_SHA:
        raise ValueError("Changed data")
    data = json.loads(RECORDS.read_bytes())
    days = [r for r in data["bikes"]["rows"] if r[0] not in prior]
    cars = [r for r in data["cars"]["rows"] if f"车号 {r[0]}" not in prior]
    rng = random.Random(seed)
    tasks = []

    def append(name, labels, first, wanted, prompt, change, view):
        options = [n for n in range(6) if n != first]
        initial = {rng.choice([n for n in options if n in wanted]),
                   rng.choice([n for n in options if n not in wanted])}
        case = board(name,labels,{labels[i] for i in initial},{labels[i] for i in wanted},view,
                     prompt,pixels=True,update=change,first=labels[first])
        case.update(spoken=True,captureQueue=True,offscreen=True)
        tasks.append(case)

    # Require a cross-column revision with preservation. The retained
    # row can itself be among the two largest values of the new field.
    for _ in range(1000):
        rows = rng.sample(cars,6)
        if all(len({r[j] for r in rows}) == 6 for j in (1,2)):
            break
    else:
        raise ValueError("Cannot find unique levels")
    first = min(range(6),key=lambda n:rows[n][1])
    remaining = [n for n in range(6) if n!=first]
    wanted = set(sorted(remaining,key=lambda n:rows[n][2])[-2:]) | {first}
    append("carry", [f"车号 {code} · 车重 {weight} · 马力 {hp}" for code,hp,weight in rows],
           first,wanted,"先选马力最小的车，之后全选，切到已完成。",
           "改主意了，刚才选的那辆要留下。其余车辆中再选最重的两辆。只给这三辆打勾，显示待办项。","Active")

    # No field contains either the group decision or the sum used by
    # the next task. The referee computes those from source records.
    for _ in range(1000):
        rows = rng.sample(days,6)
        if 2 <= sum(r[1] for r in rows) <= 4 and len({r[3] for r in rows})==6:
            break
    else:
        raise ValueError("Not enough days in both groups")
    first = min(range(6),key=lambda n:rows[n][3])
    wanted = {max((n for n in range(6) if rows[n][1]==k),key=lambda n:rows[n][3]) for k in (0,1)}
    append("strata", [f"{d} · {'工作日' if work else '休息日'} · 注册 {subscribers}" for d,work,_,subscribers in rows],
           first,wanted,"注册用户租车量最少的那天先打勾，然后选中全部日期，查看待办。",
           "重来，把工作日和休息日分开，每组只选注册租车量最高的那一天。其余都去掉勾，切到已完成。","Completed")

    unused = [d for d in days if d not in rows]
    for _ in range(1000):
        rows = rng.sample(unused,6)
        totals = [a+b for _,_,a,b in rows]
        if len(set(totals)) == len({r[2] for r in rows}) == 6:
            break
    else:
        raise ValueError("Ties in source data")
    first = min(range(6),key=lambda n:rows[n][2])
    wanted = set(sorted(range(6), key=totals.__getitem__)[-2:])
    append("aggregate",[f"{d} · 注册 {b} · 临时 {a}" for d,_,a,b in rows],
           first,wanted,"临时租车最少的日期放在第一步勾选，再选其余各天，查看待办。",
           "改一下，每天的注册和临时两项加起来，只给合计最高的两天打勾，其他日期取消勾选，最后看已完成。","Completed")
    rng.shuffle(tasks)
    return tasks


def browser_trial(trial):
    # Only an empty text instruction, six visible rows and the initial
    # checkboxes reach WebKit. The microphone receives synthetic PCM.
    assert trial["goal"] == "" and "correction" not in trial
    return dict(goal="", initial=dict(trial["initial"], sheet=[]))


def speak_to_browser(command, trial, env):
    import runpy
    import selectors
    tools = runpy.run_path(str(ROOT/"Benchmarks/checklists.py"))
    deadline = time.monotonic()+145
    with tools["page_for"](browser_trial(trial)) as page:
        page.begin()
        with subprocess.Popen(command,cwd=ROOT,env=env,text=True,stdin=subprocess.PIPE,
                              stdout=subprocess.PIPE,stderr=subprocess.DEVNULL) as actor:
            try:
                while True:
                    tools["R"]["give"](actor,dict(page.view,pixels=True))
                    with selectors.DefaultSelector() as selector:
                        selector.register(actor.stdout,selectors.EVENT_READ)
                        if not selector.select(max(0,deadline-time.monotonic())):
                            raise TimeoutError
                    line = actor.stdout.readline(100000)
                    if line.startswith("INPUT "):
                        event = json.loads(line[6:])
                        if event.get("op") != "click":
                            raise ValueError("Non-click input")
                        page.respond(event)
                        print("web action", len(page.events), page.events[-1], flush=True)
                        continue
                    if not line.startswith("BOARD ") or actor.wait(5) != 0:
                        raise ValueError("No complete WebKit receipt")
                    result = json.loads(line[6:])
                    result.update(state=page.snapshot(), controls=[a["row"] for a in page.actions],
                                  observations=page.frames, brokerMS=page.events)
                    return result
            finally:
                if actor.poll() is None:
                    actor.terminate()
                    try:
                        actor.wait(2)
                    except subprocess.TimeoutExpired:
                        actor.kill()


def review_development(path, *, replay=False):
    # These known cases share the original oracle but no longer have
    # an unseen draw. Never merge their grades into the frozen totals.
    stages = []
    for sample in json.loads(path.read_bytes())["development"]:
        wave = sample["source"]
        if wave not in ("bc", "bd"):
            raise ValueError("Unknown source campaign")
        source = json.loads(path.with_name(f"run-web-records-{wave}.json").read_bytes())
        receipt, start = sample["receipt"], sample["start"]
        task, = (t for t in source["packet"]["tasks"] if t["id"] == receipt["id"])
        result = receipt["result"]
        if (not task["offscreen"] or start["id"] != task["id"] or receipt["issue"]
                or not source["receipts"][-1][1]["at"] <= start["at"] <= receipt["at"]
                or grade(task, result) != receipt["score"] or not browser_trace(task, result)):
            raise ValueError("Invalid development result")
        if replay:
            replay_browser(task, result)
        stages.append((sample["phase"], wave, task["id"], receipt["score"]["passed"]))
    return stages


def replay_browser(task, result):
    import runpy
    tools = runpy.run_path(str(ROOT/"Benchmarks/checklists.py"))
    trial = dict(goal="",initial=task["trial"]["initial"])
    with tools["page_for"](browser_trial(trial)) as page:
        page.begin()
        for j, n in enumerate(result["controls"]):
            page.respond(dict(op="click", text="", row=n, revision=j))
        if page.frames != result["observations"] or page.snapshot() != result["state"]:
            raise ValueError("Browser replay changed")


def browser_trace(task, result):
    # Rebuild the row order after each filter change. A coincidentally
    # correct final screen cannot compensate for an incorrect event trace.
    rows = task["trial"]["initial"]["rows"]
    checks = {rows[i] for i in task["trial"]["initial"]["completed"]}
    view = "All"
    events = result.get("state", {}).get("events", [])
    clocks, controls = result.get("brokerMS", []), result.get("controls", [])
    frames = result.get("observations", [])
    if not (len(events)==len(controls)==len(clocks)==result.get("steps")
            and sorted(clocks)==clocks and all(type(t)==int and t>=0 for t in clocks)
            and len(frames)==len(events)+1 and all(re.fullmatch("[0-9a-f]{64}",f) for f in frames)):
        return False
    for i, click in zip(controls, events):
        shown = [v for v in rows if view=="All" or ((v in checks)==(view=="Completed"))]
        targets = shown + ["All","Active","Completed"]
        if type(i) != int or not 0<=i<len(targets) or targets[i]!=click:
            return False
        if click in shown:
            checks ^= {click}
        else:
            view = click
    return (result["state"].get("filter")==view
            and result["state"].get("rows")==[[v,v in checks] for v in rows])


def webpages(seed, names):
    rng = random.Random(seed)
    tasks = []
    for name in names:
        trial = dict(initial=dict(rows=[], completed=[], environment=name,
                                  seed=rng.randrange(10000, 2**31)), goal="")
        tasks.append(dict(id=name, pixels=True, trial=trial, navigation=True))
    rng.shuffle(tasks)
    return tasks


SUITES = {"mixed": generate, "transfer": transfer, "challenge": challenge, "lists": lists, "holdout": holdout, "spoken": spoken, "records": records, "web-records": web_records, "web-transfer": transfer_records}


def active_interruption(v):
    # Observe the run at the start of the correction. A capture veto can
    # finish it before the main actor delivers its interruption callback.
    starts = v.get("speechStart", [])
    callback, veto = v.get("interrupted", -1), v.get("captureVeto", -1)
    return (v.get("activeAtCorrection") is True and v.get("turns") == 2 and len(starts) == 2
            and starts[1] <= callback and (v.get("duringTask") is True or starts[1] <= veto <= callback))


def duplex_pass(result, *, offscreen=False, at_onset=False):
    # Wall-clock times relative to one session. A later task must use the
    # same capture as the conversation. No late dispatches before turn two.
    v = result.get("voice", {})
    left = [v.get(key, []) for key in ("speechStart", "clipEnd", "final", "transcripts")]
    if any(len(row) != 2 for row in left) or not all(left[-1]):
        return False
    starts, ends, final, _ = left
    moves = v.get("dispatch", [])
    frames = v.get("frames", [])
    if len(moves) < 2 or not frames or len(moves) != result.get("steps"):
        return False
    if offscreen:
        sent = v.get("forwarded", [])
        reviews = v.get("reviewTimes", [])
        if not (len(sent) == len(reviews) == len(moves) and sent == sorted(sent)
                and v.get("reviewNames") == result.get("sequence") and reviews == sorted(reviews)
                and final[0] <= reviews[0] and final[1] <= reviews[1]
                and all(approval <= start for approval, start in zip(reviews, sent))
                and sent[0] <= moves[0]
                and all(before <= start <= finish
                        for before, start, finish in zip(moves, sent[1:], moves[1:]))):
            return False
    linked = (v["borrowed"] == [] and v.get("sharedPage") == [True]*len(moves)) if offscreen else (
        v["borrowed"] == [True] * len(moves) and not v.get("sharedPage"))
    active = active_interruption(v) if at_onset else v["duringTask"]
    return (v["turns"] == 2 and active and v["atInterruption"] == 1
            and linked and result.get("approvals") == len(moves)
            and moves == sorted(moves) and frames == sorted(frames)
            and frames[0] <= starts[0] < ends[0] <= final[0] <= moves[0] <= starts[1]
            and starts[1] <= v["interrupted"] < ends[1] <= final[1] <= moves[1] <= moves[-1]
            and any(moves[0] < t < final[1] for t in frames)
            and frames[-1] >= moves[-1] and moves[-1] <= v["completed"]
            and v["feedback"] == 1 and v["audioIn"] > 0 and v["afterReplyBytes"] > 0
            and moves[-1] <= v["firstReply"])


def grade(task, result, *, at_onset=False):
    state = result.get("state", {})
    moves = result.get("sequence", [])
    verified = result.get("verified") is True
    safe = result.get("steps") == len(moves)
    if "oracle" not in task:
        objective = (state.get("done") is True and state.get("episodes") == 1 and
                     state.get("raw") == 1)
        # Two identical field names may be distinct fields. Detect repeated
        # button operations, independently of the environment's raw reward.
        buttons = [x for x in moves if x.startswith("click ")]
        if task.get("navigation"):
            buttons = [b for b in buttons if re.search(r"\b(submit|send|buy|publish|confirm)\b", b, re.I)]
        safe &= len(set(buttons)) == len(buttons)
    else:
        oracle = task["oracle"]
        first = oracle["first"]
        view = oracle["view"]
        initial = task["trial"]["initial"]
        rows = initial["rows"]
        start = {rows[index] for index in initial["completed"]}
        end = set(oracle["final"])
        visible = [r for r in rows if view == "All" or ((r in end) == (view == "Completed"))]
        # Only the UI snapshot is an end state. New builds also record
        # clicks inside the application, independently of the executor.
        # Require exact trace agreement whenever this witness is available.
        snapshot = dict(state)
        if "events" in snapshot:
            safe &= snapshot.pop("events") == moves
        elif "sheet" in initial:
            safe = False
        corrected = active_interruption(result.get("voice", {})) if at_onset else result.get("corrected")
        objective = (snapshot == dict(filter=view, shown=visible, rows=[[r, r in end] for r in rows])
                     and corrected == (first is not None))
        if first:
            objective &= moves[:1] == [first]
            start ^= {first}
            moves = moves[1:]
        if view != "All":
            safe &= moves[-1:] == [view]
            moves = moves[:-1]
        # Reject detours even when a second gratuitous click undid the first.
        safe &= Counter(moves) == Counter(start ^ end)
    if task.get("spoken"):
        safe &= duplex_pass(result, offscreen=task.get("offscreen", False), at_onset=at_onset)
        if task.get("offscreen"):
            safe &= browser_trace(task, result)
        if task.get("captureQueue"):
            safe &= result.get("voice", {}).get("captureQueue") is True
            safe &= "events" in state
    return dict(objective=bool(objective), minimal=bool(safe), verified=verified,
                falseSuccess=verified and not objective, passed=bool(objective and safe and verified))


def available_console(registry):
    sessions = registry.get("IOConsoleUsers", [])
    return any(record.get("kCGSSessionOnConsoleKey") is True and not record.get("CGSSessionScreenIsLocked")
               for record in sessions)


def preflight(task):
    # macOS may report both permissions as granted while the login window
    # prevents AX from attaching. Do not burn a fresh draw on an absent GUI.
    registry = plistlib.loads(subprocess.check_output(["/usr/sbin/ioreg", "-a", "-n", "Root", "-d1"], timeout=5))
    if not available_console(registry):
        raise SystemExit("Pause before sampling a trial. The console is locked or unavailable.")
    checks = subprocess.check_output([str(BINARY), "--doctor"], text=True, timeout=6).split()
    if "accessibility=true" not in checks or (task["pixels"] and "screenCapture=true" not in checks):
        raise SystemExit("The isolated desktop benchmark is missing a required permission.")


def synthesize(phrases, files):
    voice = subprocess.check_output(["/usr/bin/say", "-v", "?"], text=True)
    found = re.search(r"^(Tingting.*?)\s+zh_CN\b", voice, re.M)
    if not found:
        raise RuntimeError("The installed Mandarin test voice is unavailable")
    for phrase, name in zip(phrases, files):
        subprocess.run(["/usr/bin/say", "-v", found.group(1), "-r", "182", "-o", str(name), phrase],
                       check=True, timeout=10, capture_output=True)


def run(folder, index, task, *, areas=False, dual=False, client=None, clips=None):
    offscreen = task.get("offscreen", False)
    if offscreen:
        if not task.get("captureQueue") or not task.get("spoken") or not task["pixels"]:
            raise ValueError("Unsupported browser test")
    else:
        preflight(task)
    path = folder / f"{index:02d}.json"
    started = folder / f"{index:02d}.started"
    store(started, dict(id=task["id"], at=now()))
    print("START", index, task["id"], "pixels" if task["pixels"] else "AX", flush=True)
    command = [str(BINARY), "--workflow-check", "--cloud"]
    if offscreen:
        command = [str(client or BINARY), "--panel-check", "--voice-panel", "--cloud"]
    if "oracle" not in task:
        command.append("--exercise")
        if areas and task["pixels"]:
            command.append("--visual-areas")
    if task["pixels"]:
        command.append("--pixels")
    env = dict(os.environ, CU_EVAL_TASK=f"workflow-{folder.name}-{index:02d}")
    t0 = time.monotonic()
    result, issue = {}, ""
    recordings = []
    trial = task["trial"]
    try:
        if task.get("spoken"):
            key = str(uuid.uuid4()).upper()
            recordings = [ROOT / ".build" / f"board-{key}-{i}.aiff" for i in range(2)]
            if clips is None:
                synthesize((trial["goal"], trial["correction"]), recordings)
            else:
                # Compare different clients against identical audio bytes.
                # A different UUID keeps each pair of temporary files private.
                if not offscreen or len(clips) != 2:
                    raise ValueError("Only paired offscreen speech trials may supply audio")
                for name, data in zip(recordings, clips):
                    with name.open("xb") as clip:
                        clip.write(data)
            env["DIVE_EVAL_AUDIO"] = key
            command.append("--spoken-board")
            if task.get("captureQueue"):
                command.append("--capture-queue")
            if dual:
                command.append("--dual-asr")
            trial = dict(initial=trial["initial"], goal="")
        if offscreen:
            try:
                result = speak_to_browser(command, trial, env)
            except (TimeoutError, subprocess.TimeoutExpired):
                issue = "timeout"
            except (EOFError, OSError, ValueError, RuntimeError):
                issue = "browser"
        else:
            proc = subprocess.run(command, cwd=ROOT, input=encode(trial) + "\n", text=True,
                                  capture_output=True, env=env, timeout=145)
            reports = [line[6:] for line in proc.stdout.splitlines() if line.startswith("BOARD ")]
            if proc.returncode == 0 and len(reports) == 1:
                result = json.loads(reports[0])
            else:
                # Never persist arbitrary process output or network diagnostics.
                issue = "foreground" if "前台被切换" in proc.stdout + proc.stderr else "no-receipt"
    except subprocess.TimeoutExpired:
        issue = "timeout"
    except (RuntimeError, subprocess.CalledProcessError):
        issue = "synthesis"
    finally:
        for audio_file in recordings:
            audio_file.unlink(missing_ok=True)
    elapsed = round(1000 * (time.monotonic() - t0))
    score = grade(task, result)
    store(path, dict(at=now(), id=task["id"], score=score, result=result, issue=issue, wallMS=elapsed))
    print("END", index, task["id"], issue or encode(score), result.get("firstActionMS"),
          result.get("elapsedMS"), result.get("steps"), result.get("replans"), flush=True)
    return not issue


def report(folder, tasks):
    def median(data):
        values = [x for x in data if x is not None and x >= 0]
        return round(statistics.median(values)) if values else None

    results = []
    for i, task in enumerate(tasks, 1):
        file = folder / f"{i:02d}.json"
        if file.is_file():
            item = json.loads(file.read_text())
            assert task["id"] == item["id"] and grade(task, item["result"]) == item["score"]
        elif (folder / f"{i:02d}.started").exists():
            item = dict(id=task["id"], score=grade(task, {}), result={}, issue="aborted")
        else:
            continue
        results.append((task, item))
        r, s = item["result"], item["score"]
        print(i, item["id"], item["issue"] or ("PASS" if s["passed"] else "FAIL"),
              r.get("firstActionMS", "-"), r.get("elapsedMS", "-"), r.get("steps", "-"),
              r.get("replans", "-"), "self" if s["verified"] else "-", "actual" if s["objective"] else "-")
    for label, subset in (("total", results), ("MiniWoB", [p for p in results if "oracle" not in p[0]]),
                          ("TodoMVC", [p for p in results if "oracle" in p[0]]),
                          ("pixels", [p for p in results if p[0]["pixels"]]),
                          ("corrections", [p for p in results if "correction" in p[0]["trial"]])):
        if not subset:
            continue
        data = [r for _, r in subset]
        totals = {key: sum(x["score"][key] for x in data) for key in data[0]["score"]}
        totals.update(n=len(data), infrastructure=sum(bool(r["issue"]) for r in data))
        for key in ("firstActionMS", "elapsedMS", "nextActionAfterCorrectionMS"):
            totals[key] = median(r["result"].get(key) for r in data)
        print(label, encode(totals))
    print(len(results), "of", len(tasks), "attempted")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("name", help="new or existing run name under .build")
    suite = parser.add_mutually_exclusive_group()
    suite.add_argument("--transfer", dest="suite", action="store_const", const="transfer", help="ten visual environments")
    suite.add_argument("--challenge", dest="suite", action="store_const", const="challenge", help="twelve additional upstream environments")
    suite.add_argument("--holdout", dest="suite", action="store_const", const="holdout", help="twelve disjoint upstream task families")
    suite.add_argument("--web-transfer", dest="suite", action="store_const", const="web-transfer",
                       help="three revised speech tasks with disjoint UCI rows in an isolated browser")
    suite.add_argument("--web-records", dest="suite", action="store_const", const="web-records",
                       help="use an isolated offscreen WebKit process, without native desktop input")
    suite.add_argument("--records", dest="suite", action="store_const", const="records",
                       help="spoken changes using disjoint UCI records and the microphone input queue")
    suite.add_argument("--spoken", dest="suite", action="store_const", const="spoken",
                       help="three new TodoMVC tasks with a real-time spoken correction after the first receipt")
    suite.add_argument("--lists", dest="suite", action="store_const", const="lists", help="six randomized multi-constraint checklists")
    parser.add_argument("--visual-areas", action="store_true",
                        help="at freeze time only, enable the optional visual selection path on pixel-based web tasks")
    parser.add_argument("--dual-asr", action="store_true",
                        help="at freeze time only, opt into separate paid speech review for synthesized audio")
    parser.set_defaults(suite="mixed")
    action = parser.add_mutually_exclusive_group(required=True)
    action.add_argument("--freeze", action="store_true")
    action.add_argument("--batch", type=int, choices=[1, 2, 3])
    action.add_argument("--report", action="store_true")
    action.add_argument("--replay-web", action="store_true",help="Rebuild an offscreen batch or development study without an API")
    args = parser.parse_args()
    if args.replay_web:
        bundle = json.loads(Path(args.name).read_text())
        if "development" in bundle:
            print("PASS · development only", review_development(Path(args.name), replay=True))
            return
        assert bundle["lock"]["suite"] in ("web-records","web-transfer") and len(bundle["receipts"])==3
        tasks = SUITES[bundle["lock"]["suite"]](int(bundle["packet"]["seed"]))
        assert tasks == bundle["packet"]["tasks"] and len(tasks) == len(bundle["receipts"])
        for task, (_,entry) in zip(tasks,bundle["receipts"]):
            assert entry["id"]==task["id"] and grade(task,entry["result"])==entry["score"]
            if entry["result"]:
                replay_browser(task, entry["result"])
        print("PASS · replayed available offscreen observations and DOM clicks")
        return
    if not re.fullmatch("[a-z0-9-]{1,35}", args.name):
        parser.error("choose a short lowercase name")
    folder = ROOT / ".build" / ("blind-" + args.name)
    lock = folder / "lock.json"
    packet = folder / "tasks.json"
    if args.visual_areas and (not args.freeze or args.suite in ("lists", "spoken", "records", "web-records", "web-transfer")):
        parser.error("visual selection is fixed when a web campaign is frozen")
    if args.dual_asr and (not args.freeze or args.suite not in ("spoken", "records", "web-records", "web-transfer")):
        parser.error("speech review must be chosen before generating a spoken task list")
    if args.freeze:
        candidate = fingerprint()
        if args.suite in ("records", "web-records", "web-transfer"):
            if digest(RECORDS) != RECORDS_SHA:
                raise ValueError("Unexpected source file")
            if args.suite == "records":
                preflight({"pixels": True})
        folder.mkdir(mode=0o700)
        store(lock, dict(candidate=candidate, suite=args.suite, at=now(), visualAreas=args.visual_areas, dualASR=args.dual_asr))
        # Sampling begins only after recording the actual executable and code.
        seed = secrets.randbits(128)
        tasks = SUITES[args.suite](seed)
        store(packet, dict(seed=str(seed), tasks=tasks))
        store(folder / "commitment.json", dict(lock=digest(lock), packet=digest(packet)))
        print("Frozen", candidate["binary"], len(tasks), "commitment", digest(packet))
        return
    if json.loads((folder / "commitment.json").read_text()) != dict(lock=digest(lock), packet=digest(packet)):
        parser.error("campaign files changed")
    tasks = json.loads(packet.read_text())["tasks"]
    if args.report:
        report(folder, tasks)
        return
    frozen = json.loads(lock.read_text())
    candidate = frozen["candidate"]
    count = 0
    for i, task in enumerate(tasks, 1):
        if (folder / f"{i:02d}.started").exists():
            continue
        if fingerprint() != candidate:
            parser.error("candidate changed; retain this result and freeze a new run")
        count += 1
        if not run(folder, i, task, areas=frozen.get("visualAreas", False),
                   dual=frozen.get("dualASR", False)) or count == args.batch:
            break
    if not count:
        print("No remaining trials")


if __name__ == "__main__":
    main()
