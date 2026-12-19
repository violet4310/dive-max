#if DEBUG
import AppKit
import WebKit
import AVFoundation

/// Local test page only. Never attach to a user's browser or use its data store.
@MainActor enum ArenaCheck {
    static let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("同屏竞速.html")

    static func browser(_ bounds: CGRect) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let web = WKWebView(frame: bounds, configuration: config)
        web.loadFileURL(file, allowingReadAccessTo: file)
        return web
    }

    static func run() async throws {
        let before = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let bounds = CGRect(x: 0, y: 0, width: 1120, height: 855)
        let host = NSWindow(contentRect: bounds, styleMask: .borderless, backing: .buffered, defer: false)
        let web = browser(bounds)
        host.contentView = web
        defer {
            web.stopLoading()
            host.orderOut(nil)
        }
        let watch = Stopwatch()
        while web.isLoading && watch.ms < 10000 { try await sleepMS(30) }
        guard web.url?.standardizedFileURL == file.standardizedFileURL else { throw DiveError("本地测试页未加载") }
        func check(_ expr: String) async throws {
            let value = try await web.evaluateJavaScript(expr)
            guard value as? Bool == true else { throw DiveError("未通过 " + expr.brief(120)) }
        }
        func snapshot(_ name: String) async throws {
            try await sleepMS(180)
            let image = try await web.takeSnapshot(configuration: nil)
            guard let data = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data: data),
                let png = bitmap.representation(using: .png, properties: [:])
            else { throw DiveError("竞速页面预览失败") }
            try png.write(to: URL(fileURLWithPath: ".build/" + name + ".png"))
        }
        try await check("document.getElementById('start') !== null && document.body.scrollWidth<=innerWidth")
        try await snapshot("arena")
        let helpers = """
            const hit = label => {
              const node = [...document.querySelectorAll('#stage button')].find(b => b.textContent === label);
              if(!node) throw new Error('missing button '+label);
              node.click();
            };
            const begin = () => hit('起跑');
            const advance = () => document.getElementById('next').click();
            const ok = () => scores[scores.length-1].outcome==='ok';
            """
        try await check(helpers + "begin(); hit('松林'); ok()")
        try await check("advance(); begin(); hit('骑行'); ok()")
        try await check(
            "advance(); begin(); const place = () => [...document.querySelectorAll('.tile')].findIndex(b=>b.textContent==='海风'); const old = place(); hit('月光'); old!==place()"
        )
        try await check("hit('海风'); ok()")
        try await check("advance(); begin();hit('展开选项');document.querySelectorAll('.tile').length===0")
        try await sleepMS(970)
        try await check("hit('蓝调'); ok() && scores[3].ms >= 740")
        try await check(
            "advance();begin();el('remark').value='潮汐 27';hit('核对');advance();ok()&&summary(last).ok===5&&validate(JSON.parse(JSON.stringify(last)))"
        )
        try await check(
            "!validate({...last,layout:'D'}) && !validate({...last, rows:last.rows.slice(1)}) && !validate({...last,rows:last.rows.map(r=>({...r,ms:-1}))})"
        )
        try await check("restart();begin();hit('松塔');scores[0].outcome==='wrong'")
        try await check(
            "advance();el('skip').click();advance();begin();start-=46000;expire();scores[2].outcome==='timeout'")
        try await check(
            "advance();el('skip').click();advance();begin();hit('核对');scores[4].outcome==='text' && summary(last).cost===225000"
        )
        try await check("restart();el('seed').value='C';begin();document.querySelectorAll('.tile').length===6")
        host.setContentSize(NSSize(width: 390, height: 940))
        try await sleepMS(120)
        try await check("innerWidth < 500 && document.body.scrollWidth <= innerWidth")
        try await snapshot("arena-small")
        if CommandLine.arguments.contains("--report") {
            let report = file.deletingLastPathComponent().appendingPathComponent("dist/实测对比.html")
            host.setContentSize(bounds.size)
            web.loadFileURL(report, allowingReadAccessTo: report)
            let watch = Stopwatch()
            while web.isLoading && watch.ms < 8000 { try await sleepMS(25) }
            try await sleepMS(120)
            try await check(
                "q('photo').naturalWidth===960 && q('mainms').textContent==='919.5' && q('their').textContent==='1,401.5' && document.body.scrollWidth<=innerWidth"
            )
            try await snapshot("report")
            try await check(
                "q('pairs').children.length===6 && q('pairCount').textContent.includes('6 / 6') && q('verdict').textContent.includes('34.4%')"
            )
            try await check(
                "q('clocks').children[1].click();q('mainms').textContent==='878' && q('their').textContent==='1,283.5' && q('service').textContent.includes('首包')"
            )
            try await snapshot("report-body")
            try await check(
                "q('choices').children[1].click(); q('clocks').hidden && q('mainms').textContent==='821' && q('their').textContent==='1,309' && q('pairs').children.length===3"
            )
            try await check(
                "q('web').scrollIntoView(); q('screen-dive').naturalWidth===1000 && q('state-opensky').textContent.includes('2,807')"
            )
            try await sleepMS(110)
            try await snapshot("report-web")
            try await check(
                "seek(1270);q('screen-dive').dataset.key==='A' && q('screen-opensky').dataset.key==='start'")
            try await check(
                "q('layouts').children[1].click();q('state-opensky').textContent.includes('未派发') && q('cursor-opensky').hidden"
            )
            try await check("q('layouts').children[2].click(); q('play').click();playback!==0")
            try await sleepMS(90)
            try await check("q('play').click();Number(q('scrub').value)<2800 && playback===0")
            try await check(
                "q('scrub').value=2500;q('scrub').dispatchEvent(new Event('input'));q('state-dive').textContent.includes('2,498')"
            )
            try await check(
                "q('choices').children[2].click(); q('mainms').textContent==='2,019' && q('their').textContent==='1,996'"
            )
            try await check("q('variants').children[2].click(); q('word').textContent==='DUNES'")
            try await check(
                "q('choices').children[3].click(); q('mainms').textContent==='1,883' && q('confirmed').textContent==='1,280 ms'"
            )
            try await check("q('voiceMode').children[0].click();q('confirmed').textContent==='1,792 ms'")
            try await check(
                "q('voiceMode').children[1].click(); q('hits').textContent==='3 / 4' && q('confirmed').textContent==='1,050 ms' && q('turns').textContent.includes('已拦截')"
            )
            try await check(
                "q('locate').scrollIntoView(); q('rail').naturalWidth===1000 && q('ratioDive').textContent==='80.2%' && q('passes').textContent.includes('Opensky 1/3')"
            )
            try await sleepMS(120)
            try await snapshot("report-chart")
            try await check(
                "q('stations').children[1].click();q('bound-opensky').getAttribute('width')==='84' && q('ratioOpen').textContent==='49.3%'"
            )
            try await check(
                "q('threshold').value=45; q('threshold').dispatchEvent(new Event('input'));q('passes').textContent.includes('Opensky 3/3')"
            )
            try await check("q('legend').querySelector('input').click();q('bound-target').style.display==='none'")
            try await check("q('voice').scrollIntoView(); true")
            try await snapshot("report-voice")
            try await check(
                "q('clicks').scrollIntoView(); q('namesMS').textContent==='1,162' && q('toolsMS').textContent==='1,573' && q('clickTable').children.length===6"
            )
            try await snapshot("report-clicks")
            try await check(
                "q('stepTimes').children[1].click(); q('namesMS').textContent==='1,161' && q('clickVerdict').textContent.includes('慢 77 ms')"
            )
            try await check(
                "q('stepTimes').children[3].click();q('toolsMS').textContent==='2,130' && q('namesMS').textContent==='1,162'"
            )
            host.setContentSize(NSSize(width: 390, height: 900))
            try await sleepMS(120)
            try await check(
                "q('choices').children[0].click();window.scrollTo(0,0);innerWidth<500 && document.body.scrollWidth<=innerWidth && !q('clocks').hidden && q('mainms').textContent==='919.5'"
            )
            try await snapshot("report-small")
            try await check(
                "q('locate').scrollIntoView(); q('stations').children[2].click();q('ratioDive').textContent==='94.5%' && document.body.scrollWidth<=innerWidth"
            )
            try await sleepMS(120)
            try await snapshot("report-chart-small")
            try await check(
                "q('clicks').scrollIntoView();q('stepTimes').children[2].click();document.body.scrollWidth<=innerWidth")
            try await snapshot("report-clicks-small")
            print(
                "PASS · paired evidence, 4 comparisons, SSE body timing, speech failures, voice actions and narrow report"
            )
            let desktopReport = file.deletingLastPathComponent().appendingPathComponent("dist/原版同机对比.html")
            host.setContentSize(NSSize(width: 1120, height: 1040))
            web.loadFileURL(desktopReport, allowingReadAccessTo: desktopReport)
            let deskTimer = Stopwatch()
            while web.isLoading && deskTimer.ms < 8000 { try await sleepMS(25) }
            try await sleepMS(90)
            try await check(
                "q('ours').textContent==='861' && q('theirs').textContent==='2,412' && q('wins').textContent==='17' && q('gain').textContent==='64.3%' && q('chartRows').children.length===7 && document.body.scrollWidth<=innerWidth"
            )
            try await snapshot("desktop-report")
            try await check(
                "q('chartRows').children[2].click(); q('tracks').textContent.includes('星光') && q('tracks').textContent.includes('重试通过') && q('caseNote').textContent.includes('3,764')"
            )
            try await snapshot("desktop-events")
            try await check(
                "q('cases').children[2].click(); q('tracks').textContent.includes('23,218') && q('tracks').textContent.includes('327')"
            )
            try await check(
                "q('version').value='dive010'; q('version').dispatchEvent(new Event('change')); q('layouts').children[2].click(); q('chartRows').children[5].click(); q('ours').textContent==='1,264.5' && q('theirs').textContent==='2,602' && q('wins').textContent==='13' && q('caseNote').textContent.includes('未配对')"
            )
            try await check(
                "q('version').value='dive011'; q('version').dispatchEvent(new Event('change')); q('adjust').click(); q('chartRows').children[5].textContent.includes('809') && q('tracks').textContent.includes('1,293') && q('ours').textContent==='861'"
            )
            host.setContentSize(NSSize(width: 390, height: 900))
            try await sleepMS(120)
            try await check(
                "q('adjust').click();q('layouts').children[0].click();window.scrollTo(0,0);innerWidth<500 && document.body.scrollWidth<=innerWidth && q('chartRows').children[5].textContent.includes('慢 77')"
            )
            try await snapshot("desktop-report-small")
            try await check(
                "document.querySelectorAll('details').forEach(d=>d.open=true);q('detail').scrollIntoView();document.body.scrollWidth<=innerWidth"
            )
            try await snapshot("desktop-events-small")
            print("PASS · same-Mac receipts, versions, incomplete trial, corrected click, timing and narrow chart")
            let interactive = file.deletingLastPathComponent().appendingPathComponent("dist/实时智能体验证.html")
            host.setContentSize(NSSize(width: 1160, height: 1050))
            web.loadFileURL(interactive, allowingReadAccessTo: interactive)
            let reportTimer = Stopwatch()
            while web.isLoading && reportTimer.ms < 8000 { try await sleepMS(25) }
            try await check(
                """
                (()=>{
                  const rows=()=>document.querySelectorAll('#compare tbody tr').length;
                  const common=[],clean=[];
                  for(const tab of $('wave').children){
                    tab.click();
                    if(rows()!==6) return false;
                    // Retried requests stay visible even after a win.
                    if(tab.textContent.startsWith('AO') && !$('compare').innerText.includes('通过 · 请求异常'))return false;
                    if(tab.textContent.startsWith('AS') && (!$('summary').innerText.includes('仅看最终状态')
                        || !$('compare').innerText.includes('多余操作')))return false;
                    for(const choice of $('metric').options){
                      $('metric').value=choice.value;$('metric').dispatchEvent(new Event('change'));
                      if(/NaN|undefined/.test(document.body.innerText))return false
                    }
                    $('metric').value='elapsed';$('clean').click();clean.push(rows());$('clean').click();
                    $('complete').click();common.push(rows());
                    if(document.querySelector('#compare .bad'))return false;
                    $('complete').click()
                  }
                  for(const turn of $('turn').children){
                    turn.click();
                    if(!$('words').textContent || !$('end').textContent || $('track').children.length!==4)return false
                  }
                  if ($('recordPick').children.length!==9) return false;
                  for(const b of $('recordPick').children) {
                    b.click();
                    if(!$('recordSpeech').textContent || !$('recordResult').textContent
                       || $('recordRows').children.length!==6 || !$('recordTimeline').children.length
                       || /NaN|undefined/.test($('records').textContent)) return false;
                  }
                  $('recordPick').children[5].click();
                  if(!$('recordResult').textContent.includes('误报完成') ||
                     !$('recordTiming').textContent.includes('独立验收未通过'))return false;
                  $('recordPick').children[0].click();
                  for (const [value,n,missing] of [['bb',3,0],['ba',5,1],['bb',3,0]]){
                    $('clientBatch').value=value;
                    $('clientBatch').dispatchEvent(new Event('change'));
                    for(const id of ['correctOnly','noErrors','correctOnly','noErrors']){
                      $(id).click();
                      if($('clients').tBodies[0].rows.length<2 ||
                          $('clients').tFoot.rows[0].cells.length!==n || !$('clientTime').textContent ||
                          /undefined|NaN/.test($('revisions').textContent))return false;
                    }
                    if($('clients').tBodies[0].rows.length!==8 ||
                        $('clients').querySelectorAll('.missing').length!==missing)return false;
                  }
                  for(const pair of ['0','1']){
                    $('timingPair').value=pair;$('timingPair').dispatchEvent(new Event('change'));
                    for(const metric of $('mediaMetric').children){
                      metric.click();
                      if($('echo').children.length!==6 || $('echo').querySelectorAll('.measure').length!==12
                        || !$('tempoResult').textContent.includes('中位数') || /undefined|NaN/.test($('tempo').textContent))
                        return false;
                    }
                  }
                  $('mediaMetric').children[0].click();
                  for(const wave of ['be','bf']){
                    $('spokenBatch').value=wave;
                    $('spokenBatch').dispatchEvent(new Event('change'));
                    if ($('spokenPick').children.length!==4 || !$('pairSummary').textContent
                        || !$('pairMethod').textContent
                        || $('pairSummary').textContent.includes('按开口时刻') !== (wave==='bf')) return false;
                    for (const b of $('spokenPick').children) {
                      b.click();
                      if ($('spokenTable').children.length!==35 || $('spokenRun').children.length!==2
                          || $('spokenProof').children.length!==2 || !$('spokenGoal').textContent
                          || /NaN|undefined/.test($('spokenPairs').textContent)) return false;
                    }
                  }
                  $('spokenPick').children[0].click();
                  const deskCounts=[];
                  for (const task of $('deskPick').children){
                    task.click();deskCounts.push($('deskSteps').children.length);
                    for(const b of $('deskSteps').children){
                      b.click();
                      if($('deskView').querySelectorAll('.rowkeys span').length!==18 || b.getAttribute('aria-pressed')!=='true')return false;
                    }
                  }
                  if(deskCounts.join(',')!=='1,6,2' || !$('deskOutcome').textContent.includes('1/3'))return false;
                  const seen=[];
                  for(const b of $('pairPick').children){
                    b.click();
                    seen.push($('pairFrames').querySelectorAll('.used').length);
                    if(!$('pairWords').textContent || !$('pairResult').innerText)return false;
                  }
                  if(seen.join(',')!=='0,2,2,2,0')return false;
                  $('pairPick').children[3].click();
                  const marks=[];
                  for(const b of $('markPick').children){
                    b.click();
                    if(!$('markWords').textContent || $('markFrames').children.length!==5 ||
                       $('markFrames').querySelectorAll('.used').length!==2 || !$('markDetails').textContent)return false;
                    marks.push(Number($('markOutcome').classList.contains('missed')));
                  }
                  if(marks.join(',')!=='0,1,0,0')return false;
                  $('markPick').children[2].click();
                  return common.join(',')==='0,0,2,4,4,2,1,1,1,0,3,4' && clean.join(',')==='6,5,6,6,6,3,6,5,6,3,6,5'
                      && $('frames').children.length===3 && $('turn').children.length===6;
                })()
                """)
            try await snapshot("agent-report")
            host.setContentSize(NSSize(width: 390, height: 900))
            try await sleepMS(90)
            try await check("innerWidth<500 && document.body.scrollWidth<=innerWidth")
            print("PASS · matched trials, joint successes, gateway filter and voice timing")

        }
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == before else { throw DiveError("前台已切换") }
        print("PASS · WebKit layouts, five tasks, rescore, timeout, misclick, invalid JSON schema and text failure")
    }

    // Only an isolated, non-activating child panel is used here. The real
    // app, controller, scene observation and AXPress path handle every click.
    static func probe(_ number: Int, desktop: Desktop, pilot: Pilot, process: Process) async throws {
        let goals = [
            "点击「起跑」，然后点击「松林」",
            "点击「起跑」，然后我打算骑自行车去那里",
            "点击「起跑」，然后点击「月光」，然后点击「海风」",
            "点击「起跑」，然后点击「展开选项」，然后等待「蓝调」出现，然后点击「蓝调」",
            "点击「起跑」，然后把备注改为「潮汐 27」，然后点击「核对」",
        ]
        guard (1...goals.count).contains(number), process.isRunning else { throw DiveError("Unknown test case") }
        let pid = process.processIdentifier
        let load = Stopwatch()
        while load.ms < 12000 {
            if let page = try? AXReader.scan(pid), AXReader.text(page.window, kAXTitleAttribute) == "Dive Max · ready",
                page.nodes.contains(where: { $0.label == "起跑" && $0.kind == .button })
            {
                break
            }
            try await sleepMS(110)
        }
        let initial = try AXReader.scan(pid)
        guard initial.nodes.contains(where: { $0.label == "起跑" && $0.kind == .button }) else {
            print(initial.nodes.map(\.hint))
            throw DiveError("后台 WebKit 辅助功能尚未就绪")
        }
        guard let app = NSRunningApplication(processIdentifier: pid), !app.isActive, process.isRunning else {
            throw DiveError("Fixture not isolated")
        }
        let goal = goals[number - 1]
        let cloud = CommandLine.arguments.contains("--cloud")
        let voice = CommandLine.arguments.contains("--voice")
        let replay = Workbench()
        var connection: LiveTurn?
        var end = 0
        var film: WebFilm?
        defer {
            replay.stop()
            film?.cancel()
        }
        if voice {
            guard #available(macOS 26.0, *), cloud, number == 2, CGPreflightScreenCaptureAccess(),
                process.isRunning, process.executableURL == Bundle.main.executableURL,
                process.arguments == ["--fixture"], app.processIdentifier == pid,
                AXReader.text(initial.window, kAXTitleAttribute) == "Dive Max · ready"
            else {
                throw DiveError("需要已授权且受控的实时网页测试窗")
            }
            replay.mode = .cloud
            replay.tab = .desktop
            replay.target = app
            replay.cloud.shareAudio = true
            replay.cloud.shareWindow = true
            let turn = try replay.makeLive()
            connection = turn
            let file = try AVAudioFile(forReading: URL(fileURLWithPath: ".build/seed-web.aiff"))
            end = try LiveCheck.voicedEnd(file)
            replay.voice.onFinal = { text in
                guard process.isRunning, !app.isActive, app.processIdentifier == pid else { return }
                print("FINAL", text)
                pilot.submit(
                    text, to: desktop, options: RunOptions(pace: .fast, planner: turn, speech: turn.speechContext))
            }
            turn.onFailure = { [weak replay] error in
                print("Web voice error", error)
                pilot.cancel(error)
                replay?.voice.stop()
            }
            if CommandLine.arguments.contains("--record-fixture") {
                film = try WebFilm()
            }
            try await replay.voice.replay(file, remote: turn) {
                turn.start()
                film?.record(turn, voice: replay.voice)
            }
        } else {
            let planner: Planner?
            if cloud {
                guard number == 2 else { throw DiveError("云端网页测试仅适用于第 2 项") }
                planner = HTTPPlanner(options: try CloudSettings().chatOptions(studio: false))
            } else {
                guard number != 2 else { throw DiveError("语义网页测试需显式启用 --cloud") }
                planner = nil
            }
            pilot.submit(goal, to: desktop, options: RunOptions(pace: .fast, planner: planner))
        }
        let wait = Stopwatch()
        while pilot.active && wait.ms < 30000 {
            guard process.isRunning, !app.isActive else { throw DiveError("Fixture unexpectedly active") }
            if let review = pilot.approval {
                // Only assert the controlled test suggestion. Never click a
                // system dialog or accept a real user's action in this probe.
                let begin =
                    cloud && number == 2 && pilot.steps == 0 && review.details.hasSuffix(" 起跑")
                    && review.action.hasPrefix("点击 #")
                let cycling =
                    number == 2 && pilot.steps == 1 && review.details.hasSuffix(" 骑行")
                    && review.action.hasPrefix("点击 #")
                let writing = number == 5 && review.details.hasSuffix(" 备注  ·  潮汐 27") && review.action == "输入「潮汐 27」"
                print("test proposal", review.action, review.details, "at step", pilot.steps)
                guard begin || cycling || writing else {
                    throw DiveError("Unexpected test suggestion " + review.details)
                }
                if voice && begin && CommandLine.arguments.contains("--hold-approval") {
                    try await sleepMS(8400)
                    guard process.isRunning, !app.isActive, pilot.approval?.id == review.id else {
                        throw DiveError("等待确认期间会话中断")
                    }
                }
                pilot.accept(review.id)
            }
            try await sleepMS(8)
        }
        try await sleepMS(100)
        guard process.isRunning, !app.isActive else { throw DiveError("Fixture unexpectedly active") }
        let result = try AXReader.scan(pid)
        if let turn = connection {
            let offset = (turn.signalMS ?? 0) - end
            print(
                "Seed", "audio bytes", turn.audioBytes, "frames", turn.frameCount, "connect", turn.connectionMS ?? -1,
                "first transcript", turn.firstWordsMS ?? -1, "end", end, "refreshed", turn.refreshed)
            print(
                "after speech ms", "first tool", turn.firstCallMS.map { $0 - end } ?? -1, "final text",
                turn.finalWordsMS.map { $0 - end } ?? -1,
                "dispatch", pilot.firstActionMS.map { $0 + offset } ?? -1, "second change",
                pilot.receipts.last(where: { $0.level == .observed }).map { $0.ms + offset } ?? -1, "complete",
                pilot.elapsed > 0 ? pilot.elapsed + offset : -1)
            print("status", pilot.status, "text completed", turn.textDoneMS.map { $0 - end } ?? -1)
        }
        print(
            "isolated page", number, voice ? "Seed live" : cloud ? CloudSettings().model : pilot.engine, "first",
            pilot.firstActionMS ?? -1,
            "total", pilot.elapsed, "ms including 起跑", pilot.steps, "steps")
        for event in pilot.receipts { print(event.ms, event.level.rawValue, event.text) }
        guard !pilot.active, pilot.receipts.last?.level != .failed, pilot.receipts.last?.level != .stopped,
            !voice || ((connection?.frameCount ?? 0) >= 3 && !pilot.answer.isEmpty),
            result.nodes.contains(where: { $0.label == "本项通过" || $0.label == "通过" }),
            pilot.steps == [2, 2, 3, 3, 3][number - 1]
        else {
            print(result.nodes.map(\.hint))
            throw DiveError("未能核实离线页结果 " + pilot.status)
        }
        if let connection, let film {
            try film.finish(connection, pilot: pilot, end: end)
        }
    }
}
#endif
