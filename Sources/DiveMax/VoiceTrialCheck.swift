#if DEBUG
import AppKit
import WebKit

extension ArenaCheck {
    /// Exercise the shipping HTML against an actual offline audio graph.
    /// No hardware destination, microphone, user profile, or foreground window.
    static func voiceTrial() async throws {
        let before = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let bounds = CGRect(x: 0, y: 0, width: 1110, height: 860)
        let host = NSWindow(contentRect: bounds, styleMask: .borderless, backing: .buffered, defer: false)
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let offline = """
            window.AudioContext = class {
              constructor() {
                this.graph = new OfflineAudioContext(1, 8*22050, 22050);
                this.destination = this.graph.destination;
                this.state = 'running';
                this.currentTime = 0;
              }
              createBuffer(...a) {return this.graph.createBuffer(...a)}
              createBufferSource() {return this.graph.createBufferSource()}
              getOutputTimestamp() {return this.output}
              async resume() {}
              async close() {this.state='closed'}
            };
            """
        config.userContentController.addUserScript(
            WKUserScript(source: offline, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        let web = WKWebView(frame: bounds, configuration: config)
        host.contentView = web
        defer {
            web.stopLoading()
            host.orderOut(nil)
        }
        let page = file.deletingLastPathComponent().appendingPathComponent("dist/语音竞速.html")
        web.loadFileURL(page, allowingReadAccessTo: page)
        let watch = Stopwatch()
        while web.isLoading && watch.ms < 9000 { try await sleepMS(25) }
        guard web.url?.standardizedFileURL == page.standardizedFileURL else { throw DiveError("未加载离线竞速页") }
        func check(_ js: String) async throws {
            let value = try await web.evaluateJavaScript(js)
            guard value as? Bool == true else { throw DiveError("语音竞速未通过 " + js.brief(160)) }
        }
        func snapshot(_ name: String) async throws {
            try await sleepMS(150)
            let image = try await web.takeSnapshot(configuration: nil)
            guard let data = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data: data),
                let png = bitmap.representation(using: .png, properties: [:])
            else { throw DiveError("预览失败") }
            try png.write(to: URL(fileURLWithPath: ".build/" + name + ".png"))
        }
        let helpers = """
            const hit=()=>document.querySelector('#stage button').click();
            const target=()=>[...document.querySelectorAll('.choice')].findIndex(b=>b.textContent==='骑行');
            const pick=i=>document.querySelectorAll('.choice')[i].click();
            const last=()=>runs[runs.length-1];
            const advance=ms=>{pending.ctx.currentTime=pending.begin+(ms+audio.end)/1000;display(pending)};
            const restart=()=>{$('next').click();hit()};
            """
        try await check(
            helpers
                + "AudioContext.toString().includes('OfflineAudioContext') && samples.length>40000 && document.body.scrollWidth<=innerWidth"
        )
        try await snapshot("voice-trial")
        try await check("hit();pending.ctx.graph instanceof OfflineAudioContext && $('load').disabled")
        // Render the exact source and start offset scheduled by play().
        try await check(
            """
            let checked=false;
            pending.ctx.graph.startRendering().then(buf=>{
              const p=buf.getChannelData(0);
              let end=p.length;
              while(end>0 && Math.abs(p[end-1])<0.01) end--;
              checked=Math.ceil(50*(end/buf.sampleRate-delay))*20===audio.end && p.slice(0,delay*buf.sampleRate).every(v=>v===0);
            });true
            """)
        let timer = Stopwatch()
        while timer.ms < 4000 {
            if try await web.evaluateJavaScript("checked") as? Bool == true { break }
            try await sleepMS(30)
        }
        try await check("checked && pending.begin===delay")
        try await check("advance(920);hit();target()===1 && pending.first===920")
        try await snapshot("voice-choices")
        try await check(
            "pick(1);last().outcome==='ok' && last().total>=920 && last().clock==='render' && valid(last())")
        try await check("restart();true")
        try await check(
            "advance(1200);pending.ctx.output={performanceTime:performance.now(),contextTime:pending.ctx.currentTime-.06};hit();target()===5 && Math.abs(pending.first-1140)<15 && pending.clock==='output'"
        )
        try await check("pick(2);last().outcome==='wrong' && valid(last())")
        try await check("restart();true")
        try await check("advance(1250);hit();target()===3")
        try await check("pick(3);last().outcome==='ok' && runs.every(valid)")
        try await snapshot("voice-results")
        try await check("restart();true")
        try await check("advance(-230);hit();last().outcome==='early' && last().first===-230 && valid(last())")
        try await check("restart();true")
        try await check("advance(45001);last().outcome==='timeout' && valid(last())")
        try await check("restart();true")
        try await check("$('abort').click();last().outcome==='stop' && valid(last())")
        try await check("restart();true")
        try await check("pending.ctx.state='suspended';display(pending);last().outcome==='lost' && valid(last())")
        try await check("restart();true")
        try await check("finish(pending,'hidden');last().outcome==='hidden' && runs.every(valid)")
        try await check(
            """
            const historyData=JSON.parse(JSON.stringify(payload()));
            const invalid=d=>{try{ingest(d);return false}catch{return true}};
            ingest(historyData)===0 && invalid({...historyData,hash:'different'}) &&
            invalid({...historyData,rows:[{...runs[0],first:-1}]}) &&
            invalid({...historyData,rows:[{...runs[0],total:0}]}) &&
            invalid({...historyData,rows:[{...runs[0],clock:'none'}]})
            """)
        try await check("runs.length=0;ingest(historyData)===8 && $('rows').children.length===8 && !$('save').disabled")
        host.setContentSize(NSSize(width: 390, height: 900))
        try await sleepMS(120)
        try await check("ready();innerWidth<500 && document.body.scrollWidth<=innerWidth")
        try await snapshot("voice-small")
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == before else {
            throw DiveError("测试期间前台发生变化")
        }
        print(
            "PASS · offline PCM, voice-end clock, three layouts, first click, early, wrong, timeout, stop, hidden, interruptions, JSON and narrow layout"
        )
    }
}
#endif
