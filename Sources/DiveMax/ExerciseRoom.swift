#if DEBUG
import WebKit

/// A separate, offline WebKit referee. It owns the seed, hidden environment
/// and score. No navigation, system input or access to a user's documents.
/// The only command is an index into the last published visible controls.
@MainActor enum ExerciseRoom {
    private static let scan = #"""
        const clean = text => (text || "").replace(/\s+/g," ").trim().slice(0,76);
        const items = [], regions = new Set();
        for (const e of document.querySelectorAll("body *")) {
          if (e.closest("#query,#reward-display,#sync-task-cover,#click-canvas")) continue;
          const style = getComputedStyle(e);
          if (style.visibility !== "visible" || style.display === "none" ||
              +style.opacity === 0 || e.disabled || e.getAttribute("aria-disabled")==="true") continue;
          const native=e.matches("a[href],button,input,[role=button],[role=tab],[role=option],[role=menuitem],[role=checkbox]");
          // Event presence lets custom controls be represented. No event bodies,
          // DOM identifiers, values hidden by CSS or evaluator metadata are read.
          const clickable=native || !!e.onclick || !!e.__onclick ||
            !!window.jQuery?._data?.(e,"events")?.click || style.cursor==="pointer";
          if (!clickable) continue;
          if (!native && e.querySelector("button,a[href],input,[role=button]")) continue;
          const r=e.getBoundingClientRect();
          const left=Math.max(0,r.left),top=Math.max(0,r.top);
          const right=Math.min(innerWidth,160,r.right),bottom=Math.min(innerHeight,210,r.bottom);
          if (right-left<2 || bottom-top<2) continue;
          const x=(left+right)/2,y=(top+bottom)/2;
          const hit=document.elementFromPoint(x,y);
          if (!hit || !e.contains(hit)) continue;
          const box=[left,top,right-left,bottom-top].map(v=>Math.round(v*4));
          if (regions.has(String(box))) continue;
          regions.add(String(box));
          const toggle=e.matches("input[type=checkbox],input[type=radio],[role=checkbox]");
          const state=toggle ? ((e.checked || e.getAttribute("aria-checked")==="true")?"on":"off") :
            (e.getAttribute("aria-selected")==="true" || e.getAttribute("aria-pressed")==="true" ? "selected":"");
          const title=clean(e.labels?.[0]?.innerText) || clean(e.innerText) ||
            clean(e.getAttribute("aria-label")) || clean(e.getAttribute("alt")) ||
            (e.matches("input[type=button],input[type=submit],input[readonly]") ? clean(e.value) : "");
          items.push({role:toggle?"toggle":"button", state, title:title || ("Control "+(items.length+1)),box});
        }
        return items
        """#

    private static func next() async throws -> [String: Any] {
        guard let line = await Task.detached(operation: { readLine() }).value,
            line.utf8.count <= 320,
            let obj = try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any]
        else {
            throw DiveError("缺少网页测评输入")
        }
        return obj
    }

    private static func emit(_ object: [String: Any]) throws {
        print(try HTTPPlanner.json(object))
        fflush(stdout)
    }

    static func run() async throws {
        let start = try await next()
        guard let name = start["name"] as? String, let seed = start["seed"] as? Int,
            seed > 0, seed <= Int(Int32.max), !NSApp.isActive
        else { throw AgentRecord.invalid }
        let extended = start["viewport"] as? Bool == true
        let html = try WebExercise.source(name)
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 160, height: 210), configuration: config)
        // Nothing is ever attached to a window. The original episode logic
        // runs inside a document restricted by the pinned offline CSP.
        view.loadHTMLString(html, baseURL: nil)
        for _ in 0..<160 {
            if !view.isLoading,
                (try? await view.evaluateJavaScript("!!window.core && !!core.cover_div")) as? Bool == true
            {
                break
            }
            try await sleepMS(25)
        }
        let raw = try await view.callAsyncJavaScript(
            """
            Math.seedrandom(String(seed));
            core.EPISODE_MAX_TIME=145000;
            // Hidden WebKit views throttle animation ticks. Keep the
            // scoring logic unchanged, expose settled controls to all.
            if (extended && window.jQuery?.fx) window.jQuery.fx.off=true;
            document.getElementById("timer-countdown").parentElement.style.display="none";
            core.startEpisodeReal();
            return document.getElementById("query").innerText;
            """, arguments: ["seed": seed, "extended": extended], in: nil, contentWorld: .page)
        guard let goal = raw as? String, (1...700).contains(goal.count), !Policy.sensitive(goal) else {
            throw AgentRecord.invalid
        }
        var revision = 0
        while revision <= 18 {
            try await sleepMS(360)
            guard
                let state = try await view.evaluateJavaScript(
                    """
                    ({done:WOB_DONE_GLOBAL,raw:WOB_RAW_REWARD_GLOBAL,episodes:WOB_EPISODE_ID})
                    """) as? [String: Any]
            else { throw AgentRecord.invalid }
            if state["done"] as? Bool == true {
                try emit(["score": state])
                return
            }
            let visible = try await view.callAsyncJavaScript(scan, arguments: [:], in: nil, contentWorld: .page)
            guard let rows = visible as? [[String: Any]], rows.count <= 90 else { throw AgentRecord.invalid }
            let shot = WKSnapshotConfiguration()
            // The WebKit thumbnail inherits the host backing scale even
            // offscreen. Normalize it to the exact geometry seen by every peer.
            shot.snapshotWidth = NSNumber(value: 640 / (NSScreen.main?.backingScaleFactor ?? 1))
            shot.afterScreenUpdates = false
            let frame = try await view.takeSnapshot(configuration: shot)
            guard let tiff = frame.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff),
                bitmap.pixelsWide == 640, bitmap.pixelsHigh == 840,
                let jpeg = bitmap.representation(using: .jpeg, properties: [.compressionFactor: 0.88]),
                jpeg.count <= 320_000
            else { throw DiveError("网页截图尺寸无效") }
            try emit([
                "rows": rows, "revision": revision, "jpeg": jpeg.base64EncodedString(),
                "width": 640, "height": 840, "goal": goal,
            ])
            let action = try await next()
            if action["close"] as? Bool == true { return }
            guard revision < 18, action["revision"] as? Int == revision, !NSApp.isActive else {
                throw AgentRecord.invalid
            }
            if extended, let dir = action["scroll"] as? String, ["up", "down"].contains(dir) {
                // Use one neutral page of vertical motion for all clients.
                // We cannot safely infer the intended pane among two lists.
                _ = try await view.callAsyncJavaScript(
                    """
                    const panes=[...document.querySelectorAll("body *")].filter(node=>{
                        const box=node.getBoundingClientRect();
                        return ["auto","scroll"].includes(getComputedStyle(node).overflowY) &&
                            node.scrollHeight>node.clientHeight+1 && box.width>0 && box.height>0 &&
                            box.top<210 && box.left<160 && box.bottom>0 && box.right>0;
                    });
                    if (panes.length!==1 || WOB_DONE_GLOBAL) return false;
                    const pane=panes[0],was=pane.scrollTop;
                    pane.scrollTop+=Math.round(pane.clientHeight*0.78)*direction;
                    return was!==pane.scrollTop;
                    """, arguments: ["direction": dir == "up" ? -1 : 1], in: nil, contentWorld: .page)
                revision += 1
                continue
            }
            guard
                let row = action["row"] as? Int, rows.indices.contains(row),
                let box = rows[row]["box"] as? [Int], box.count == 4,
                let now = try await view.callAsyncJavaScript(scan, arguments: [:], in: nil, contentWorld: .page)
                    as? NSArray,
                now.isEqual(to: rows), !NSApp.isActive
            else { throw DiveError("网页在点选前变动") }
            let x = Double(box[0] * 2 + box[2]) / 8, y = Double(box[1] * 2 + box[3]) / 8
            let sent = try await view.callAsyncJavaScript(
                """
                if (WOB_DONE_GLOBAL) return false;
                const target=document.elementFromPoint(x,y);
                if (!target || target.closest("#sync-task-cover,#reward-display")) return false;
                const focusable=target.closest("input,button,select,textarea,a[href],[tabindex]");
                for (const type of ["mousedown","mouseup","click"]) {
                    const accepted=target.dispatchEvent(new MouseEvent(type,{bubbles:true,cancelable:true,
                        clientX:x,clientY:y,button:0,buttons:type==="mousedown"?1:0,view:window}));
                    // dispatchEvent alone does not perform the focus change
                    // of a native mouse press on a read-only input.
                    if (type==="mousedown" && accepted && focusable) {
                        // An offscreen document can update activeElement
                        // without notifying the page. Never deliver focus
                        // twice or borrow the system app's actual focus.
                        const before=document.activeElement;
                        let observed=false;
                        const note=()=>{ observed=true; };
                        focusable.addEventListener("focus",note);
                        focusable.focus({preventScroll:true});
                        focusable.removeEventListener("focus",note);
                        if (extended && before!==focusable && document.activeElement===focusable && !observed)
                            focusable.dispatchEvent(new FocusEvent("focus",{relatedTarget:before}));
                    }
                }
                return true;
                """, arguments: ["x": x, "y": y, "extended": extended], in: nil, contentWorld: .page)
            guard sent as? Bool == true else { throw AgentRecord.invalid }
            revision += 1
        }
    }
}
#endif
