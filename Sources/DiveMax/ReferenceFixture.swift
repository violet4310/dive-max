#if DEBUG
import AppKit

/// Independent, non-activating source for the two-window test. All data
/// reaches the agent through the same AX reader and selection as the sheet.
/// This process never receives answers, target state or cloud credentials.
@MainActor enum ReferenceFixture {
    private static let key = "DIVE_EVAL_REFERENCE"
    private static let title = "Dive Max · offline reference"

    static func mount(_ panel: NSPanel) -> Bool {
        guard let raw = ProcessInfo.processInfo.environment[key] else { return false }
        guard let data = Data(base64Encoded: raw), let lines = try? JSONDecoder().decode([String].self, from: data),
            (1...20).contains(lines.count), lines.allSatisfy({ (1...90).contains($0.count) })
        else { exit(3) }
        let size = NSSize(width: 820, height: 34 + 30 * lines.count)
        let content = NSView(frame: NSRect(origin: .zero, size: size))
        for (i, line) in lines.enumerated() {
            let field = NSTextField(labelWithString: line)
            field.font = .monospacedSystemFont(ofSize: 13, weight: i == 0 ? .semibold : .regular)
            field.frame = NSRect(x: 20, y: size.height - CGFloat(i + 1) * 30 - 6, width: 780, height: 24)
            guard field.intrinsicContentSize.width < 780 else { exit(3) }
            content.addSubview(field)
        }
        panel.title = title
        panel.setContentSize(size)
        panel.contentView = content
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.isFloatingPanel = false
        panel.level = .normal
        panel.center()
        panel.orderBack(nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 12) { exit(4) }
        return true
    }

    static func read(_ lines: [String], destination: pid_t) async throws -> ReferenceText {
        let child = Process()
        child.executableURL = Bundle.main.executableURL
        child.arguments = ["--fixture"]
        var env = ProcessInfo.processInfo.environment.filter {
            ["PATH", "HOME", "LANG", "TMPDIR", "CU_EVAL_TASK", "DYLD_FRAMEWORK_PATH", "DYLD_LIBRARY_PATH"].contains(
                $0.key)
        }
        env[key] = try JSONEncoder().encode(lines).base64EncodedString()
        child.environment = env
        child.standardInput = FileHandle.nullDevice
        child.standardOutput = FileHandle.nullDevice
        try child.run()
        defer {
            if child.isRunning {
                child.terminate()
                child.waitUntilExit()
            }
        }
        let pid = child.processIdentifier, clock = Stopwatch()
        guard pid != destination else { throw AgentRecord.invalid }
        var reason = "not ready"
        while child.isRunning, clock.ms < 7500 {
            do {
                let page = try AXReader.scan(pid)
                let named = AXReader.text(page.window, kAXTitleAttribute) == title
                let background = NSRunningApplication(processIdentifier: pid)?.isActive == false
                guard !page.privateFields, !page.truncated else { throw AgentRecord.invalid }
                let rows = ReferenceText.candidates(page.nodes)
                // A titled AppKit panel may expose its title as an extra
                // static AX row. Select only the body, as in the sheet.
                // Reject any other missing, reordered or unexpected rows.
                let selected = Set(rows.indices.filter { rows.count == lines.count || rows[$0] != title })
                if named && background, let clip = try? ReferenceText(rows, selected: selected), clip.lines == lines {
                    return clip
                }
                reason =
                    "named=\(named) inactive=\(background) titleRow=\(rows.contains(title)) elements=\(page.nodes.count) read=\(rows.count)/\(lines.count) equal=\(rows==lines)"
            } catch { reason = error.localizedDescription }
            try await sleepMS(80)
        }
        if CommandLine.arguments.contains("--inspect") {
            print("reference diagnostic", reason, "running", child.isRunning)
        }
        throw DiveError("无法从独立窗口回读完整资料")
    }
}
#endif
