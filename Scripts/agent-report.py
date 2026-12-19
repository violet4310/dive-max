#!/usr/bin/env python3
"""Render an offline comparison from recomputed grades and relative event clocks."""
from pathlib import Path
from statistics import median
import json
import runpy

ROOT=Path(__file__).resolve().parents[1]
DATA=ROOT/"Research/measurements/agent-012"
AUDIT=runpy.run_path(str(ROOT/"Benchmarks/audit-workflows.py"))
PEERS=runpy.run_path(str(ROOT/"Benchmarks/compare.py"))
WEB=runpy.run_path(str(ROOT/"Benchmarks/web_compare.py"))
read=lambda name: json.loads((DATA/(name+".json")).read_text(encoding="utf-8"))
AGENTS=("dive","freefall","opensky")
TOPICS={
    "buy-ticket":"按要求选择机票","generate-number":"生成符合条件的数字后提交",
    "click-tab-2-medium":"在标签页中查找链接","email-inbox-delete":"在模拟收件箱中定位邮件",
    "count-sides":"从图像判断多边形边数","form-sequence":"按要求设置多项表单",
    "nu-2044":"找出最后一位运动员","nu-3491":"按进球范围选人","nu-600":"核对末名选手国籍",
    "nu-470":"按出现次数选解说员","nu-2703":"最小直径陨石坑的纬度","nu-1203":"常规赛观众峰值",
    "nu-1690":"节目集数","nu-3068":"首轮跳得最远的选手",
    "archive":"看颜色标记并归档","routing":"报价失效后改选并确认",
    "social-media-all":"逐条标记指定账号的帖子","click-color":"按颜色选图形","odd-or-even":"逐行标注奇偶并提交",
    "choose-date-medium":"选择日历日期并提交","click-tab-2":"切换选项卡找链接",
    "click-checkboxes-transfer":"筛选并提交复选项",
    "click-checkboxes-large":"多选长清单并提交","scroll-text-2":"按要求滚动文本区",
    "identify-shape":"辨认几何图形","tic-tac-toe":"井字棋抉择",
    "social-media":"在信息流里定位操作","click-collapsible-2-nodelay":"展开面板查找链接",
}


def comparison(name,web=False):
    data=read(name)
    if web:
        WEB["verify"](data)
    else:
        PEERS["verify"](data)
    assert len(data["records"])==18
    cases=[]
    for i,task in enumerate(data["tasks"]):
        key=task["name"] if web else task["ids"][0] if "ids" in task else task["kind"]
        results={}
        for item in data["records"]:
            if item["index"]!=i+(not web):
                continue
            first=item["events"][0] if web and item["events"] else item.get("first",-1)
            # A failed API call can precede a successful action. Keep both
            # signals so the full sample and filtered view agree on success.
            missing=item["reason"]=="environment"
            fault=bool(item.get("failed") or item.get("refused") or missing)
            status="缺失" if missing else ("通过" if item["objective"] else "未操作" if first<0 else "未完成")
            if fault and not missing:
                status+=" · 请求异常"
            results[item["agent"]]=dict(first=first,elapsed=item["elapsed"],ok=item["objective"],status=status,fault=fault,
                steps=len(item.get("actions",[])))
        assert set(results)==set(AGENTS)
        cases.append(dict(label=TOPICS[key],results=results))
    return cases


def checklist(name):
    referee=runpy.run_path(str(ROOT/"Benchmarks/checklists.py"))
    bundle=read("checklist-"+name)
    referee["verify"](bundle)
    assert len(bundle["records"])==18
    cases=[]
    for i,task in enumerate(bundle["tasks"]):
        results={}
        for r in bundle["records"]:
            if r["index"]!=i:
                continue
            times=r["inputMS"]
            ok=r["grade"]["passed"]
            end=r["grade"]["objective"]
            fault=bool(r["failed"] or r.get("refused"))
            status="通过" if ok else "多余操作" if end else "未完成" if times else "未操作"
            if r["agent"]=="dive" and ok and r["reason"]!="verified":
                status+=" · 未自证"
            if r["agent"]=="dive" and not end and r["reason"]=="verified":
                status+=" · 误报"
            if fault:
                status+=" · 请求异常"
            # The broker clocks submissions. Do not replace a missing
            # click with zero, a timeout or the duration of an agent turn.
            results[r["agent"]]=dict(first=times[0] if times else -1,elapsed=times[-1] if times else -1,
                ok=ok,objective=end,status=status,fault=fault,steps=len(times))
        assert set(results)==set(AGENTS)
        rows=referee["pool"][task["table"]]["rows"]
        cases.append(dict(label=f"表 {i+1} · {rows} 行",results=results))
    return cases


def speech(batch):
    bundle=read("run-spoken-"+batch)
    AUDIT["regrade"]("spoken-"+batch,bundle)
    assert bundle["lock"]["dualASR"]
    labels={"delivery":"快递","invoices":"账单","dispatch":"派工"}
    data=[]
    for _,receipt in bundle["receipts"]:
        src=receipt["result"]
        events=src["voice"]
        onset=events["speechStart"][1]
        end=events["clipEnd"][1]
        action=events["dispatch"][events["atInterruption"]]
        done=events["completed"]
        assert onset<=events["interrupted"]<=end<=events["final"][1]<=action<=done<=events["firstReply"]
        data.append(dict(label=batch.upper()+" "+labels[receipt["id"]],goal=events["transcripts"][1],passed=receipt["score"]["passed"],
            cancel=events["interrupted"]-onset,asr=events["final"][1]-end,action=action-end,done=done-end,
            audio=events["firstReply"]-end,clicks=[t-end for t in events["dispatch"] if t>=end]))
    assert len(data)==3
    return data


def versions(batch):
    h=runpy.run_path(str(ROOT/"Benchmarks/revisions.py"))
    series=read("revisions-"+batch)
    h["verify"](series)
    data=[]
    for i,task in enumerate(series["tasks"]):
        slots={}
        for entry in (r for r in series["records"] if r["index"]==i):
            events=entry["inputMS"]
            slots[entry["agent"]]=dict(passed=entry["grade"]["passed"],state=entry["grade"]["objective"],
                requests=entry["requests"],count=len(events),last=events[-1] if events else None,
                failed=entry["failed"],refused=entry["refused"],missed=entry["missed"],
                details=entry.get("details",{}))
        blocked=i==series.get("blocked",{}).get("index")
        assert set(slots)==(set() if blocked else set(h["roster"](series["lock"])))
        data.append(dict(rows=h["tables"][task["table"]]["rows"],order=task["order"],
                         label=str(i+1),blocked=blocked,entries=slots))
    return data


def record_trials(batch):
    bundle=read("run-web-records-"+batch)
    AUDIT["regrade"]("web-records-"+batch,bundle)
    titles={"carry":"保留后换列","strata":"重新分组","aggregate":"相加后排序","weight-cut":"车重与马力","daily-groups":"按日期分组","rental-mix":"两类租车量"}
    data=[]
    for task,(_,receipt) in zip(bundle["packet"]["tasks"],bundle["receipts"]):
        trial=task["trial"]
        result=receipt["result"]
        v=result.get("voice",{})
        state=result.get("state",{})
        events=state.get("events",[])
        if result:
            assert AUDIT["suite"]["browser_trace"](task,result)
            assert events==result["sequence"] and len(events)==len(v["forwarded"])==len(v["dispatch"])
            assert result["approvals"]==len(v["reviewTimes"])==len(v["reviewNames"])
        rows=trial["initial"]["rows"]
        # Do not infer an earlier click from a granted confirmation.
        # Only the independent page log can establish which inputs landed.
        chosen=[rows.index(name) for name,checked in state.get("rows",[]) if checked]
        data.append(dict(label=batch.upper()+" · "+titles[task["id"]],goal=trial["goal"],change=trial["correction"],
            initial=trial["initial"]["completed"],wanted=[rows.index(x) for x in task["oracle"]["final"]],
            rows=rows,chosen=chosen,view=state.get("filter"),expected=task["oracle"]["view"],
            score=receipt["score"],issue=receipt["issue"],events=events,
            voice={k:v.get(k,[]) for k in ["transcripts","speechStart","clipEnd","final",
                                          "reviewNames","reviewTimes","forwarded","dispatch"]},
            interruption=v.get("interrupted",-1),completed=v.get("completed",-1)))
    assert len(data)==3
    return data


def paired_voice(batch):
    comparison = runpy.run_path(str(ROOT/"Benchmarks/voice_pairs.py"))
    bundle = read("voice-pairs-"+batch)
    comparison["verify"](bundle)
    titles = dict(ordinal="按排名选取", reference="保留并比较", difference="逐行求差", adjacent="屏幕相邻项",
                  chronology="日期顺序", rooms="两室温度", carry="改口后加选", extremes="两项极值")
    pairs = []
    for i, pair in enumerate(bundle["schedule"]):
        task = pair["task"]
        trial = task["trial"]
        rows = trial["initial"]["rows"]
        results = {}
        for entry in bundle["receipts"][2*i:2*i+2]:
            r = entry["result"]
            v = r.get("voice",{})
            state = r.get("state",{})
            results[entry["client"]] = dict(score=entry["score"], issue=entry["issue"],
                page=comparison["page_match"](task,entry), active=v.get("duringTask",False),
                onset=entry.get("onset"), atStart=v.get("activeAtCorrection"), veto=v.get("captureVeto",-1),
                view=state.get("filter"), selected=[rows.index(name) for name,on in state.get("rows",[]) if on],
                events=state.get("events",[]), status=r.get("status",""), replans=r.get("replans",0),
                voice={k:v.get(k,[]) for k in ("transcripts","speechStart","clipEnd","final","forwarded","reviewTimes")},
                interrupted=v.get("interrupted",-1), completed=v.get("completed",-1))
        pairs.append(dict(title=titles[task["id"]],goal=trial["goal"],correction=trial["correction"],
            initial=trial["initial"]["completed"], rows=rows, order=pair["order"], results=results,
            wanted=[rows.index(x) for x in task["oracle"]["final"]], view=task["oracle"]["view"]))
    return pairs


def desk_trials():
    # Only positions and relative times remain. Replay every click so an
    # edited end state cannot silently disagree with the interactive trace.
    desk=runpy.run_path(str(ROOT/"Benchmarks/desk_pair.py"))
    bundle=read("desk-ak")
    desk["verify"](bundle)
    records=[]
    for task,r in zip(bundle["tasks"],bundle["records"]["own"]):
        checks=set(task["initial"])
        view="All"
        for event in r["events"]:
            if type(event) is int and 0 <= event < 6:
                checks ^= {event}
            elif event in ("Active","Completed","All"):
                view=event
            else:
                raise ValueError("Unreplayable page event")
        assert r["rows"]==[[k,k in checks] for k in range(6)] and r["filter"]==view
        assert r["shown"]==[k for k in range(6) if view=="All" or (k in checks)==(view=="Completed")]
        assert r["consistent"] and len(r["events"]) == r["steps"] == r["approvals"]
        records.append(dict(initial=task["initial"],goal=r["key"],events=r["events"],clock=r["domClockMS"],
                            elapsed=r["elapsedMS"],passed=r["grade"]["passed"],verified=r["verified"]))
    return records


def main():
    series=speech("ag")+speech("ah")
    waves=[comparison("comparison-aa"),comparison("comparison-ab"),
           comparison("web-ac",True),comparison("web-ad",True),comparison("web-aj",True),comparison("web-ao",True),
           checklist("ar"),checklist("as"),checklist("at"),checklist("au"),
           comparison("web-ax",True),comparison("web-ay",True)]
    AUDIT["timed_pictures"]()
    stamps=[dict(mode=t["indexed"],place=t["result"],ms=t["ASR"]+t["elapsed"])
            for t in read("timed-pictures")["attempts"]]
    pairs=AUDIT["frame_pairs"]()
    marks=AUDIT["bookmark_comparisons"]()
    data=dict(pairedSpeech=paired_voice("be"),meters=paired_voice("bf"),waves=waves,turns=series,frames=stamps,desk=desk_trials(),records=record_trials("az")+record_trials("bc")+record_trials("bd"),
              versions=versions("ba"),paired=versions("bb"),cadence=AUDIT["cadence"](),pairs=pairs,marks=marks,
              metrics={k:median(v[k] for v in series) for k in ("cancel","asr","action","done")})
    packed=json.dumps(data,ensure_ascii=False,separators=(",",":")).replace("<",r"\u003c")
    doc=(ROOT/"Research"/"agent.html.in").read_text(encoding="utf-8")
    assert doc.count("__RESULTS__")==1
    output=ROOT/"dist"/"实时智能体验证.html"
    output.parent.mkdir(exist_ok=True)
    output.write_text(doc.replace("__RESULTS__",packed),encoding="utf-8")
    print(f"PASS · {sum(len(cases)*len(AGENTS) for cases in waves)} comparison records, "
          f"{len(series)} spoken corrections, 9 record trials, 8 matched speech pairs, 44 client runs, 24 loopback timing runs, {len(stamps)} timeline replays, {len(data['desk'])} page traces")


if __name__=="__main__":
    main()
