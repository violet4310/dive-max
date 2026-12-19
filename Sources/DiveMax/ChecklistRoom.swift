#if DEBUG
import WebKit

/// Read a public reference next to a real TodoMVC list. This nonpersistent
/// WebKit view never joins a window or reads the desktop. It knows neither
/// the natural-language instructions nor the two expected answers.
@MainActor enum ChecklistRoom {
    private static let layout = #"""
        const style = document.createElement('style');
        style.textContent=`
          * {transition:none!important;animation:none!important}
          body {margin:0!important;width:640px;max-width:none;min-width:0;background:white;}
          #source {box-sizing:border-box;width:624px;margin:8px auto 10px;color:#142d40;}
          #source div {font:11px/15px Menlo,monospace;white-space:pre;padding:0 3px}
          #source div:nth-child(odd){background:#edf3f6}
          #source div:first-child{background:#22464c;color:white}
          .todoapp{margin:0 8px;box-shadow:none;border:1px solid #ccc}
          header,.toggle-all,.toggle-all-label,.clear-completed,.info,.destroy,.todo-count{display:none!important}
          .todo-list li label {font:17px/24px system-ui;padding:11px 12px 11px 55px;white-space:nowrap}
          .todo-list li .toggle {height:40px}
          .footer{position:relative;height:33px;padding:10px 0}
          .footer::before {display:none}
          .filters {position:relative;z-index:2;display:flex;justify-content:center;gap:12px;margin:5px auto}
          .filters li a {font:16px system-ui;padding:5px 12px}
          .filters li a.selected {background:#184c52;color:white;border-color:#184c52}
        `;
        document.head.append(style);
        const sheet=document.createElement('section');sheet.id='source';
        for(const line of lines){
          const p=document.createElement('div');p.textContent=line;sheet.append(p)
        }
        document.body.prepend(sheet);
        // Publish only rendered controls, their current state and visible
        // static labels. No DOM nodes, hidden rows or event handlers leave.
        window.listTargets=()=>[...document.querySelectorAll('#source div,.todo-list li input.toggle,.filters a')];
        window.listView=()=>listTargets().map(e=>{
          const r=e.getBoundingClientRect(), toggle=e.matches('.toggle'), link=e.matches('a');
          const label=toggle?e.closest('li').querySelector('label'):e;
          const b=label.getBoundingClientRect();
          if((toggle||link) && document.elementFromPoint(r.left+r.width/2,r.top+r.height/2)!==e)
            throw Error("Covered control");
          if([r,b].some(x=>x.left<0||x.top<0||x.right>640||x.bottom>840||x.width<1||x.height<1)
            || label.scrollWidth>label.clientWidth+1)throw Error("Clipped content");
          return {title:label.textContent,role:toggle?'toggle':link?'button':'label',
            state:toggle?(e.checked?'on':'off'):(e.matches('.selected')?'selected':''),
            box:[r.left,r.top,r.width,r.height].map(Math.round)}
        });
        await document.fonts.ready;
        return true
        """#

    static func run() async throws {
        let input = try await ExerciseRoom.next(limit: 16000)
        guard !NSApp.isActive, let rows = input["rows"] as? [String], rows.count == 6,
            let completed = input["completed"] as? [Int], completed.count == 2, Set(completed).count == 2,
            completed.allSatisfy(rows.indices.contains),
            let sheet = input["sheet"] as? [String], sheet.isEmpty || (3...25).contains(sheet.count),
            (rows + sheet).allSatisfy({ !$0.isEmpty && $0.count <= 90 && !Policy.sensitive($0) }),
            Set(rows).count == rows.count
        else { throw AgentRecord.invalid }
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 640, height: 840), configuration: config)
        view.loadHTMLString(try TaskBoard.checklistHTML(), baseURL: nil)
        for _ in 0..<160 {
            if !view.isLoading,
                (try? await view.evaluateJavaScript("!!document.querySelector('.new-todo')")) as? Bool == true
            {
                break
            }
            try await sleepMS(25)
        }
        try await TaskBoard.populate(view, rows: rows, completed: completed)
        _ = try await view.callAsyncJavaScript(layout, arguments: ["lines": sheet], in: nil, contentWorld: .page)
        for revision in 0...18 {
            try await sleepMS(180)
            guard !NSApp.isActive,
                let nodes = try await view.evaluateJavaScript("listView()") as? [[String: Any]],
                (sheet.count + 3...sheet.count + 9).contains(nodes.count)
            else { throw AgentRecord.invalid }
            let jpeg = try await ExerciseRoom.snapshot(view)
            // A planner can keep a smaller copy of an earlier frame. The
            // referee independently computes that exact encoding. Never
            // accept arbitrary images from an adapter or add pixels to its view.
            let historyID = try ExerciseRoom.historyID(jpeg)
            try ExerciseRoom.emit([
                "rows": nodes, "revision": revision, "jpeg": jpeg.base64EncodedString(), "historyID": historyID,
                "width": 640, "height": 840,
            ])
            let command = try await ExerciseRoom.next()
            if command["score"] as? Bool == true {
                let snapshot = try await TaskBoard.grade(view, timed: false)
                print(snapshot)
                fflush(stdout)
                return
            }
            guard let i = command["row"] as? Int, nodes.indices.contains(i), revision < 18,
                command["revision"] as? Int == revision, nodes[i]["role"] as? String != "label",
                let current = try await view.evaluateJavaScript("listView()") as? NSArray,
                current.isEqual(to: nodes), !NSApp.isActive
            else { throw DiveError("清单目标失效") }
            let result = try await view.callAsyncJavaScript(
                """
                const el=listTargets()[index];
                if(!el.matches('input.toggle,.filters a'))return false;
                el.click();return true;
                """, arguments: ["index": i], in: nil, contentWorld: .page)
            guard result as? Bool == true else { throw AgentRecord.invalid }
        }
    }
}
#endif
