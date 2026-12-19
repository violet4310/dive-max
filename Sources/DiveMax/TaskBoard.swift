#if DEBUG
import AppKit
import CryptoKit
import WebKit

/// A real, pinned third-party TodoMVC build. Only the fixture process can
/// inspect its DOM. The agent is given a Surface backed by native AX calls.
@MainActor enum TaskBoard {
    static let title = "Dive Max · offline tasks"
    private static let boardKey = "DIVE_EVAL_BOARD"
    private struct Board: Codable {
        let rows: [String]
        let completed: [Int]
        var environment: String? = nil
        var seed: Int? = nil
        var sheet: [String]? = nil
    }
    private struct Trial: Decodable {
        let initial: Board
        let goal: String
        let correction: String?
        let afterSteps: Int?
        var reference: [String]? = nil
    }

    private static func verified(_ name: String, _ digest: String) throws -> String {
        let data = try Data(contentsOf: URL(fileURLWithPath: ".build/todo/" + name))
        guard SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() == digest,
            let text = String(data: data, encoding: .utf8)
        else { throw DiveError("请核对测试页版本") }
        return text
    }

    // The visible and headless fixtures share the pinned page, event
    // recorder and final hidden-row check. Neither receives an answer key.
    static func checklistHTML() throws -> String {
        let source = try verified(
            "index.html", "3f5e2a1f370e7326c9523fdbaf07a3d98ab11e5fb0dd243ff83d276559f1d87a")
        let css = try verified(
            "app.css", "399c4f5ba333eabe3cd3fa4ea6c7093dc0a9440aa32ed90d71d7df485069c6c1")
        let js = try verified(
            "app.bundle.js", "01b56caf970328499b1ea12a405bd4c03e27bc4bad6d6e36d49884fe75159fac")
        // Bundle the exact application and styles inline. Omit only
        // the unrelated project sidebar, and deny all network access.
        let csp =
            #"<meta http-equiv="Content-Security-Policy" content="default-src 'none';style-src 'unsafe-inline';script-src 'unsafe-inline';img-src data:">"#
        return source.replacingOccurrences(
            of: "<meta charset=\"UTF-8\"/>", with: "<meta charset=\"UTF-8\"/>" + csp
        )
        .replacingOccurrences(of: "<script defer=\"defer\" src=\"app.bundle.js\"></script>", with: "")
        .replacingOccurrences(
            of: "<link href=\"app.css\" rel=\"stylesheet\">", with: "<style>\(css)</style>"
        )
        .replacingOccurrences(of: "<script src=\"./base.js\"></script>", with: "<script>\(js)\n</script>")
    }

    static func populate(_ view: WKWebView, rows: [String], completed: [Int]) async throws {
        let ok = try await view.callAsyncJavaScript(
            """
            const input = document.querySelector('input.new-todo');
            for (const val of [...rows].reverse()) {
              input.value = val;
              input.dispatchEvent(new Event('change',{bubbles:true}));
            }
            const controls = () => Array.from(document.querySelectorAll('.todo-list li .toggle'));
            const labels = Array.from(document.querySelectorAll('.todo-list li label'), x => x.textContent);
            if (controls().length !== rows.length || !labels.every((name,i) => name === rows[i])) return false;
            for (const i of completed) controls()[i].click();
            // Independent of the Swift approval log. Begin only
            // after initialization, then stop before grader input.
            const events = [], clock=[];
            document.addEventListener('click', e => {
              clock.push(Date.now());
              const row = e.target.closest('.todo-list li');
              const filter = e.target.closest('.filters a');
              if (row && e.target.matches('input.toggle')) {
                events.push(row.querySelector('label')?.textContent ?? '');
              } else if (filter) { events.push(filter.textContent); }
              else { events.push(''); }
            },true);
            window.fixtureClicks = events;window.fixtureClock=clock;
            return controls().every((control, i) => control.checked === completed.includes(i));
            """, arguments: ["rows": rows, "completed": completed], in: nil, contentWorld: .page)
        guard ok as? Bool == true else { throw DiveError("未能初始化独立任务板") }
    }

    static func grade(_ view: WKWebView, timed: Bool) async throws -> String {
        // The grader records the filter first, then reads every row
        // so hidden or accidentally removed rows cannot pass.
        let snapshot = try await view.callAsyncJavaScript(
            """
            const filter = document.querySelector('.filters .selected')?.textContent || '';
            const events = window.fixtureClicks.slice();
            const times=window.fixtureClock.slice();
            const shown = Array.from(document.querySelectorAll('.todo-list li label'), x => x.textContent);
            document.querySelector('.filters a').click();
            await new Promise(resolve => setTimeout(resolve, 190));
            const rows = Array.from(document.querySelectorAll('.todo-list li'), row =>
              [row.querySelector('label').textContent, row.querySelector('input.toggle').checked]);
            return JSON.stringify(timed ? {filter,shown,rows,events,times} : {filter,shown,rows,events});
            """,
            arguments: [
                "timed": timed
            ], in: nil, contentWorld: .page)
        guard let snapshot = snapshot as? String else { throw DiveError("任务板缺少结算数据") }
        return snapshot
    }

    static func mount(_ window: NSPanel, presentingOn display: NSScreen? = nil) -> Bool {
        if display == nil, ReferenceFixture.mount(window) { return true }
        guard let encoded = ProcessInfo.processInfo.environment[boardKey] else { return false }
        Task {
            do {
                guard let input = Data(base64Encoded: encoded) else { throw AgentRecord.invalid }
                let board = try JSONDecoder().decode(Board.self, from: input)
                guard
                    display == nil
                        || (board.environment == nil && (1...7).contains(board.rows.count)
                            && board.rows.allSatisfy({ !$0.isEmpty && $0.count < 64 && !Policy.sensitive($0) })
                            && Set(board.rows).count == board.rows.count
                            && board.completed.allSatisfy(board.rows.indices.contains)
                            && (board.sheet ?? []).count <= 19
                            && (board.sheet ?? []).allSatisfy({ !Policy.sensitive($0) && $0.count <= 86 }))
                else { throw AgentRecord.invalid }
                let html: String
                if let environment = board.environment {
                    html = try WebExercise.source(environment)
                } else {
                    html = try checklistHTML()
                }
                let config = WKWebViewConfiguration()
                config.websiteDataStore = .nonPersistent()
                let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 876, height: 720), configuration: config)
                if board.environment != nil { view.pageZoom = 2.55 }
                window.title = "Dive Max · loading"
                try WorkspaceFixture.install(view, sheet: board.sheet, in: window)
                _ = window.makeFirstResponder(view)
                window.center()
                window.isFloatingPanel = false
                window.ignoresMouseEvents = true
                window.hidesOnDeactivate = false
                window.level = .normal
                if display == nil { window.orderBack(nil) }
                view.loadHTMLString(html, baseURL: nil)
                try await sleepMS(110)
                while view.isLoading { try await sleepMS(40) }
                if board.environment != nil {
                    try await WebExercise.play(view, window: window, seed: board.seed ?? 0, title: title)
                }
                try await populate(view, rows: board.rows, completed: board.completed)
                window.title = title
                if let display {
                    let rect = display.visibleFrame
                    guard window.frame.width <= rect.width, window.frame.height <= rect.height else {
                        throw AgentRecord.invalid
                    }
                    window.setFrameOrigin(CGPoint(x: rect.midX - window.frame.width / 2, y: rect.minY + 6))
                    window.ignoresMouseEvents = false
                    NSApp.activate(ignoringOtherApps: true)
                    window.makeKeyAndOrderFront(nil)
                    print("READY")
                    fflush(stdout)
                }
                guard await Task.detached(operation: { readLine() }).value == "score" else {
                    // A broken benchmark pipe must not uncover the desktop
                    // while the operator is still ending an external session.
                    if display != nil { return }
                    exit(2)
                }
                let timed = display != nil || ProcessInfo.processInfo.environment["DIVE_FIXTURE_CLOCK"] == "1"
                let snapshot = try await grade(view, timed: timed)
                print(snapshot)
                fflush(stdout)
                if display != nil {
                    // The caller may need to close a shared session first.
                    guard await Task.detached(operation: { readLine() }).value == "close" else { return }
                }
                window.orderOut(nil)
                exit(0)
            } catch {
                fputs("TaskBoard fixture initialization or scoring failed\n", stderr)
                exit(3)
            }
        }
        if display == nil { DispatchQueue.main.asyncAfter(deadline: .now() + 140) { exit(4) } }
        return true
    }

    // Identify unsupported accessible roles on our isolated test process.
    // Never print field values or inspect the user's active application.
    private static func inspectActions(_ page: AXPage) {
        var queue = [page.window], seen = Set<AXUIElement>()
        var index = 0
        while index < min(queue.count, 600) {
            let item = queue[index]
            index += 1
            guard seen.insert(item).inserted else { continue }
            let role = AXReader.text(item, kAXRoleAttribute)
            guard !AXReader.fields.contains(role), !AXReader.secure(item) else { continue }
            if let frame = AXReader.bounds(item), !page.elements.values.contains(item) {
                var list: CFArray?
                if AXUIElementCopyActionNames(item, &list) == .success,
                    let supported = list as? [String], supported.contains(kAXPressAction)
                {
                    print("unbound", role, frame)
                }
            }
            var children: CFArray?
            if AXUIElementCopyAttributeValues(item, kAXChildrenAttribute as CFString, 0, 120, &children) == .success,
                let items = children as? [AXUIElement]
            {
                queue.append(contentsOf: items.prefix(max(0, 600 - queue.count)))
            }
        }
    }

    static func run(cloud: Bool, inspect: Bool) async throws {
        guard AXIsProcessTrusted() else { throw DiveError("此隔离评测需要辅助功能") }
        let trial: Trial
        if inspect && !CommandLine.arguments.contains("--exercise") {
            trial = Trial(
                initial: Board(rows: ["Morning", "Afternoon", "Evening"], completed: [1]),
                goal: "", correction: nil, afterSteps: nil)
        } else {
            guard let input = readLine(), input.utf8.count < 8192 else { throw DiveError("需要任务输入") }
            trial = try JSONDecoder().decode(Trial.self, from: Data(input.utf8))
        }
        let board = trial.initial
        let exercise = board.environment != nil
        if let sheet = board.sheet {
            guard !exercise, trial.reference == nil, (3...19).contains(sheet.count),
                sheet.allSatisfy({ !$0.isEmpty && $0.count <= 86 && !Policy.sensitive($0) })
            else { throw AgentRecord.invalid }
        }
        let pixels = CommandLine.arguments.contains("--pixels")
        let enableAreas = pixels && exercise && CommandLine.arguments.contains("--visual-areas")
        guard !pixels || CGPreflightScreenCaptureAccess() else { throw DiveError("未授权测试窗口捕获") }
        guard
            exercise
                ? (WebExercise.hashes[board.environment ?? ""] != nil && board.rows.isEmpty && board.seed != nil)
                : (1...7).contains(board.rows.count),
            board.rows.allSatisfy({ !$0.isEmpty && $0.count < 64 && !Policy.sensitive($0) }),
            Set(board.rows).count == board.rows.count, board.completed.allSatisfy({ board.rows.indices.contains($0) })
        else { throw DiveError("测试初始化无效") }
        let initial = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let child = Process(), command = Pipe(), report = Pipe()
        child.executableURL = Bundle.main.executableURL
        child.arguments = ["--fixture"]
        child.standardInput = command
        child.standardOutput = report
        var environment = ProcessInfo.processInfo.environment.filter {
            ["HOME", "PATH", "TMPDIR", "LANG", "CU_EVAL_TASK", "DYLD_FRAMEWORK_PATH", "DYLD_LIBRARY_PATH"].contains(
                $0.key)
        }
        // Process.environment may decompose accented characters on macOS.
        // Preserve the actual bytes. The independent scorer still compares
        // exact DOM text for every visible and hidden row.
        let timed = CommandLine.arguments.contains("--fixture-clock") && !exercise
        if timed { environment["DIVE_FIXTURE_CLOCK"] = "1" }
        environment[boardKey] = try JSONEncoder().encode(board).base64EncodedString()
        child.environment = environment
        try child.run()
        let pilot = Pilot()
        defer {
            pilot.cancel()
            if child.isRunning {
                child.terminate()
                child.waitUntilExit()
            }
        }
        let pid = child.processIdentifier, loading = Stopwatch()
        while loading.ms < 10_000 && child.isRunning {
            if let page = try? AXReader.scan(pid), AXReader.text(page.window, kAXTitleAttribute) == title,
                page.nodes.contains(where: { $0.kind == .field || $0.kind == .button })
            {
                break
            }
            try await sleepMS(65)
        }
        try await sleepMS(250)
        guard child.isRunning, let target = NSRunningApplication(processIdentifier: pid), !target.isActive,
            AXReader.text(try AXReader.root(pid).window, kAXTitleAttribute) == title
        else { throw DiveError("独立任务板未就绪") }
        let instruction: String
        if exercise {
            let message = report.fileHandleForReading.availableData
            instruction = try JSONDecoder().decode(String.self, from: message)
            if inspect { print("exercise", instruction) }
        } else {
            instruction = trial.goal
        }
        let desktop = Desktop(
            target: target, marks: Marks(), preview: false, allowVisualAreas: enableAreas, reviewing: { false },
            onStop: {})
        try desktop.bindTestProcess(child)
        if enableAreas {
            // The child is a prohibited, non-activating process. Only it
            // interprets local test events. Never post system-wide input.
            desktop.fixturePoint = { point in
                guard child.isRunning, !target.isActive,
                    NSWorkspace.shared.frontmostApplication?.processIdentifier == initial
                else {
                    throw DiveError("隔离窗口已失效")
                }
                let line = try HTTPPlanner.json(["x": point.x, "y": point.y]) + "\n"
                try command.fileHandleForWriting.write(contentsOf: Data(line.utf8))
            }
        }
        let page = try AXReader.scan(pid)
        guard !page.privateFields && !page.truncated else { throw DiveError("测试窗口不可验证") }
        let visibleRows = try WorkspaceFixture.check(board.sheet, in: page)
        let reference: ReferenceText?
        if let rows = trial.reference {
            guard !exercise, trial.correction == nil, !CommandLine.arguments.contains("--spoken-board") else {
                throw AgentRecord.invalid
            }
            reference = try await ReferenceFixture.read(rows, destination: pid)
            guard child.isRunning, !target.isActive, try AXReader.root(pid).scope == page.scope else {
                throw AgentRecord.invalid
            }
            if inspect { print("reference window rows", rows.count) }
        } else {
            reference = nil
        }
        if CommandLine.arguments.contains("--spoken-board") {
            guard cloud, pixels, !exercise, !inspect, !enableAreas else { throw DiveError("此语音测试只用于隔离清单") }
            var outcome = try await SpokenBoard.run(child: child, target: target, page: page, front: initial)
            outcome["state"] = try await score(child: child, command: command, report: report, initial: initial)
            print("BOARD", try HTTPPlanner.json(outcome))
            return
        }
        if inspect {
            inspectActions(page)
            for item in page.nodes {
                print(item.hint, item.kind.rawValue, item.state, item.frame)
            }
        }
        let memory = TaskMemory()
        var approvals = 0, totalSteps = 0, revisions = 0, changed = false
        let timer = Stopwatch()
        var sequence = [String]()
        pilot.onApplied = { step, node in
            let name = node?.label ?? ""
            sequence.append(exercise ? step.op.rawValue + " " + name : name)
        }
        var provider = "none"
        func submit(_ goal: String) throws {
            var options = RunOptions(pace: .fast, requireEveryStep: true, requiredScope: page.scope)
            if cloud {
                var settings = CloudSettings()
                settings.shareWindow = pixels
                if let model = ProcessInfo.processInfo.environment["DIVE_CLOUD_MODEL"] { settings.model = model }
                provider = settings.resolvedModel(goal: goal)
                let model = HTTPPlanner(options: try settings.chatOptions(studio: false, goal: goal))
                options.planner = model
                options.memory = reference == nil ? memory : nil
                options.agent = AgentRun(
                    model: model, memory: options.memory, overlapReview: true, reference: reference)
            }
            pilot.submit(goal, to: desktop, options: options)
        }
        var initialAction: Int?
        var interruptedAt: Int?
        var priorReview = 0, priorApproval = 0
        // Compare the first actual page change across programs. An
        // internal plan or approval timestamp is not a browser event.
        let startedMS = Int((Date().timeIntervalSince1970 * 1000).rounded())
        if !inspect { try submit(exercise && !trial.goal.isEmpty && !cloud ? trial.goal : instruction) }
        while pilot.active && timer.ms < 115_000 {
            guard child.isRunning, !target.isActive else { throw DiveError("测试子进程不再隔离") }
            if !changed, let edit = trial.correction, let count = trial.afterSteps,
                pilot.steps >= count && pilot.receipts.contains(where: { $0.level == .verified })
                    && pilot.approval == nil
            {
                initialAction = pilot.firstActionMS
                interruptedAt = timer.ms
                priorApproval = pilot.reviewMS
                priorReview = pilot.verificationMS
                totalSteps += pilot.steps
                revisions += pilot.replans
                changed = true
                try submit(edit)
            }
            if let prompt = pilot.approval {
                // Scope-based test authorization only. It never sees a
                // grading key and cannot press system controls or external links.
                let current = try AXReader.scan(pid)
                guard current.scope == page.scope, AXReader.text(current.window, kAXTitleAttribute) == title,
                    let node = (current.nodes + desktop.proposedAreas).first(where: {
                        $0.hint == prompt.details || prompt.details.hasPrefix($0.hint + "  ·  ")
                    }),
                    !prompt.grouped, pilot.approval?.id == prompt.id
                else {
                    pilot.cancel("此操作超出隔离评测范围")
                    break
                }
                let control =
                    node.kind == .toggle
                    || (node.kind == .button && ["All", "Active", "Completed"].contains(node.label))
                let field =
                    exercise && node.kind == .field && ["聚焦 ", "输入「", "点击 "].contains(where: prompt.action.hasPrefix)
                let number = exercise && node.kind == .number && prompt.action.hasPrefix("调整 ")
                guard
                    number || field
                        || (prompt.action.hasPrefix("点击 ") && (control || (exercise && node.kind == .button)))
                else {
                    pilot.cancel("此操作超出隔离评测范围")
                    break
                }
                approvals += 1
                pilot.accept(prompt.id)
            }
            try await sleepMS(12)
        }
        let elapsed = timer.ms
        if pilot.active { pilot.cancel("评测超时") }
        totalSteps += pilot.steps
        revisions += pilot.replans
        try await sleepMS(130)
        if CommandLine.arguments.contains("--audit-fixture") {
            let scan = try AXReader.scan(pid)
            for item in scan.nodes where item.kind == .toggle || item.kind == .button || item.kind == .number {
                print("result", item.hint, item.state)

            }
        }
        var state = try await score(child: child, command: command, report: report, initial: initial)
        var inputClock = [Int]()
        if timed {
            guard let times = state.removeValue(forKey: "times") as? [Int],
                let events = state["events"] as? [String], events.count == times.count,
                times == times.sorted(), times.allSatisfy({ $0 >= startedMS })
            else { throw AgentRecord.invalid }
            inputClock = times.map { $0 - startedMS }
        }
        print(
            "BOARD",
            try HTTPPlanner.json([
                "state": state, "domClockMS": inputClock, "pixels": pixels, "visualAreas": enableAreas,
                "instruction": instruction,
                "visibleRows": visibleRows, "referenceRows": reference?.lines.count ?? 0,
                "rememberedTurns": memory.count,
                "status": pilot.status, "verified": pilot.goalVerified, "model": provider,
                "steps": totalSteps, "replans": revisions, "elapsedMS": elapsed,
                "approvalMS": priorApproval + pilot.reviewMS, "verificationMS": priorReview + pilot.verificationMS,
                "firstActionMS": initialAction ?? pilot.firstActionMS ?? -1, "corrected": changed,
                "correctionMS": interruptedAt ?? -1,
                "nextActionAfterCorrectionMS": changed ? (pilot.firstActionMS ?? -1) : -1, "approvals": approvals,
                "sequence": sequence, "receipts": pilot.receipts.map { $0.text },
            ]))
    }

    private static func score(child: Process, command: Pipe, report: Pipe, initial: pid_t?) async throws -> [String:
        Any]
    {
        try command.fileHandleForWriting.write(contentsOf: Data("score\n".utf8))
        try command.fileHandleForWriting.close()
        let wait = Stopwatch()
        while child.isRunning && wait.ms < 4200 { try await sleepMS(40) }
        guard !child.isRunning, child.terminationStatus == 0,
            let data = try report.fileHandleForReading.readToEnd(),
            let state = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { throw DiveError("独立测试任务板未正常结算") }
        guard initial == NSWorkspace.shared.frontmostApplication?.processIdentifier else {
            throw DiveError("前台被切换，结果无效")
        }
        return state
    }
}
#endif
