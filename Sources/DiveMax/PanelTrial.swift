#if DEBUG
import AppKit
import SwiftUI

/// The scoring process owns the application state. This side receives one
/// visible panel at a time and can only echo an action on a visible control.
/// No desktop, files, script, keyboard, pointer or third-party session access.
@MainActor final class PanelTrial: Surface {
    let sandbox = false
    let supportsNamedEdits = true
    private var readback = [Int: String]()
    let scope = "isolated-panel"
    private struct Row: Decodable {
        let title: String
        let role: String
        let state: String?
        let accent: String?
        let box: [Int]?
        let readback: String?
    }

    private struct Page: Decodable {
        let rows: [Row]
        let jpeg: Data?
        let width: Int?
        let height: Int?
        let viewport: Bool?
        let instruction: String?
        let reference: [String]?
        let pixels: Bool?
        let revision: Int
    }

    let pictures = RevisionSignal()
    private(set) var view = Scene(scope: "isolated-panel", nodes: []) {
        didSet { if view.revision != oldValue.revision { pictures.notify() } }
    }
    private var instruction: String?
    private var reference: ReferenceText?
    private var pixels = false
    var didDispatch: (() -> Void)?
    private var changes = 0
    private var revision = -1
    private var spoken = false

    private func receive(_ line: String? = nil) throws {
        guard let input = line ?? readLine(), input.utf8.count < 500_000 else { throw DiveError("测试窗口输入中断") }
        let page = try JSONDecoder().decode(Page.self, from: Data(input.utf8))
        if spoken {
            guard page.instruction == nil, page.reference == nil, page.jpeg != nil, page.viewport != true,
                page.revision == revision + 1,
                page.rows.allSatisfy({
                    $0.role == "toggle" || ($0.role == "button" && ["All", "Active", "Completed"].contains($0.title))
                })
            else { throw AgentRecord.invalid }
        }
        guard page.revision > revision, (1...(page.jpeg == nil ? 12 : 90)).contains(page.rows.count) else {
            throw DiveError("测试窗口内容无效")
        }
        if let lines = page.reference {
            guard revision == -1 else { throw AgentRecord.invalid }
            reference = try ReferenceText(lines, selected: Set(lines.indices))
        }
        if revision == -1 { pixels = page.pixels == true }
        revision = page.revision
        let external = page.jpeg != nil
        let width = external ? 640 : 860
        let height = external ? 840 : 36 + 46 * page.rows.count
        if let image = page.jpeg {
            guard page.width == width, page.height == height, (500...320000).contains(image.count),
                image.starts(with: [0xff, 0xd8]), page.reference == nil
            else { throw AgentRecord.invalid }
        }
        var nodes = [Node]()
        readback.removeAll()
        for (i, row) in page.rows.enumerated() {
            guard let role = Node.Kind(rawValue: row.role), [.button, .toggle, .field, .label].contains(role),
                !row.title.isEmpty, row.title.count <= 90, !Policy.sensitive(row.title)
            else { throw DiveError("开发窗口控件无效") }
            if role == .field { readback[i + 1] = row.readback }
            var rect = CGRect(x: 16, y: 18 + i * 46, width: width - 32, height: 40)
            if external {
                guard let box = row.box, box.count == 4, [.toggle, .button, .label].contains(role),
                    (0...width).contains(box[0]), (0...height).contains(box[1]),
                    (1...(width + 1)).contains(box[2]), (1...(height + 1)).contains(box[3]),
                    box[0] + box[2] <= width + 1, box[1] + box[3] <= height + 1
                else { throw AgentRecord.invalid }
                rect = CGRect(x: box[0], y: box[1], width: box[2], height: box[3])
            }
            nodes.append(
                Node(
                    id: i + 1, label: row.title, kind: role,
                    frame: rect, state: row.state ?? ""))
        }
        view = Scene(
            scope: scope, nodes: nodes, revision: String(page.revision),
            bounds: CGRect(x: 0, y: 0, width: width, height: height),
            inputs: external ? (page.viewport == true ? [.click, .scroll] : [.click]) : [.click, .type])
        // Accent is visible only in the image. It is not serialized to the
        // task model as a property or as a synthetic accessibility hint.
        if let jpeg = page.jpeg {
            guard pixels else { throw AgentRecord.invalid }
            view.image = jpeg
        } else if pixels {
            let panel = VStack(alignment: .leading, spacing: 6) {
                ForEach(nodes) { node in
                    HStack(spacing: 14) {
                        if let accent = page.rows[node.id - 1].accent {
                            let colors: [String: Color] = [
                                "blue": .blue, "green": .green, "orange": .orange, "purple": .purple,
                            ]
                            Circle().fill(colors[accent] ?? .gray).frame(width: 22, height: 22)
                        }
                        Text(node.label).lineLimit(1).minimumScaleFactor(0.7)
                        Spacer()
                        if node.kind == .toggle {
                            Image(systemName: node.state == "on" ? "checkmark.square.fill" : "square")
                        }
                        if node.kind == .button {
                            Image(systemName: node.indicatesSelection ? "checkmark" : "chevron.right")
                        }
                    }.font(.system(size: 17, weight: node.kind == .label ? .regular : .medium))
                        .padding(.horizontal, 14).frame(width: 828, height: 40)
                        .background(
                            node.kind == .label ? Color.clear : Color.white, in: RoundedRectangle(cornerRadius: 8))
                }
            }.padding(.horizontal, 16).frame(width: CGFloat(width), height: CGFloat(height))
                .foregroundStyle(Color.black).background(Color(white: 0.94))
            let renderer = ImageRenderer(content: panel)
            guard let cg = renderer.cgImage,
                let bytes = NSBitmapImageRep(cgImage: cg).representation(
                    using: .jpeg, properties: [.compressionFactor: 0.82])
            else { throw DiveError("未能绘制测试窗口") }
            view.image = bytes
        }
        instruction = page.instruction
    }

    func start() async throws {}
    func observe(vision: TextScan, image: Bool) async throws -> Scene {
        var copy = view
        if !image { copy.image = nil }
        return copy
    }
    func mark(_ items: [Node], numbered: Bool) {}
    func finish(keepMarks: Bool) {}

    func apply(_ step: Intent, to target: Node?, in scene: Scene) async throws {
        guard scene.scope == scope, scene.revision == view.revision, changes < 18 else { throw AgentRecord.invalid }
        if step.op == .scroll, view.inputs?.contains(.scroll) == true, ["up", "down"].contains(step.value) {
            print(
                "INPUT",
                try HTTPPlanner.json(["op": "scroll", "direction": step.value, "revision": revision] as [String: Any]))
            fflush(stdout)
            changes += 1
            try receive()
            return
        }
        guard let target, view.nodes.contains(target),
            (step.op == .click && [.button, .toggle].contains(target.kind))
                || (step.op == .type && target.kind == .field && target.state == "empty" && step.value.count <= 120)
        else { throw DiveError("不支持此窗口操作") }
        let request: [String: Any] = [
            "row": target.id - 1, "op": step.op.rawValue, "text": step.op == .type ? step.value : "",
            "revision": revision,
        ]
        let encoded = try HTTPPlanner.json(request)
        try MicrophoneCapture.checkInput()
        if spoken { didDispatch?() }
        print("INPUT", encoded)
        fflush(stdout)
        changes += 1
        if spoken {
            // Reading the browser reply can take hundreds of milliseconds.
            // Keep microphone delivery and cancellation running throughout.
            guard let line = await Task.detached(operation: { readLine() }).value else { throw AgentRecord.invalid }
            try receive(line)
        } else {
            try receive()
        }
    }

    func verify(_ step: Intent, target: Node?, before: Scene) async throws -> ResultCheck {
        guard before.revision != view.revision else { return .unknown }
        if step.op == .scroll { return changed(before) ? .observed("视口已变化") : .unknown }
        guard let target else { return .unknown }
        let existing = view.nodes.filter { $0.label == target.label && $0.kind == target.kind }
        if existing.count == 1, let updated = existing.first {
            if updated.confirmsToggle(from: target) { return .verified("开关已更新 " + updated.state) }
            if target.kind == .button && !target.indicatesSelection && updated.indicatesSelection {
                return .verified("已选中")
            }
            // Keep the actual echo with the surface. The planner only
            // receives the same receipt as it would from native AX.
            if target.kind == .field && updated.state == "filled", readback[updated.id] == step.value {
                return .verified("文本已写入")
            }
        }
        return changed(before) ? .observed("界面已更新") : .unknown
    }
    private func changed(_ before: Scene) -> Bool {
        // A repaint is only an observation, never a semantic receipt.
        before.nodes != view.nodes
            || (view.inputs?.contains(.scroll) == true && before.image != nil && before.image != view.image)
    }

    /// External adapters receive only the same rendered frame and visible
    /// control list. The grading process owns state, future pages and goals.
    static func renderPages() throws {
        let room = PanelTrial()
        while let line = readLine() {
            try room.receive(line)
            guard let jpeg = room.view.image, let bounds = room.view.bounds else { throw AgentRecord.invalid }
            let rows: [[String: Any]] = room.view.nodes.map { node in
                [
                    "id": node.id, "title": node.label, "role": node.kind.rawValue, "state": node.state,
                    "box": [Int(node.frame.minX), Int(node.frame.minY), Int(node.frame.width), Int(node.frame.height)],
                ]
            }
            let visible: [String: Any] = [
                "jpeg": jpeg.base64EncodedString(), "rows": rows,
                "width": Int(bounds.width), "height": Int(bounds.height), "revision": room.revision,
            ]
            print(try HTTPPlanner.json(visible))
            fflush(stdout)
        }
    }

    static func run() async throws {
        if CommandLine.arguments.contains("--checklist-room") {
            try await ChecklistRoom.run()
            return
        }
        if CommandLine.arguments.contains("--web-room") {
            try await ExerciseRoom.run()
            return
        }
        if CommandLine.arguments.contains("--render-pages") {
            try renderPages()
            return
        }
        let room = PanelTrial(), pilot = Pilot()
        if CommandLine.arguments.contains("--web-actor") {
            print("READY")
            fflush(stdout)
        }
        if CommandLine.arguments.contains("--voice-panel") {
            guard CommandLine.arguments.contains("--cloud"), CommandLine.arguments.contains("--capture-queue"),
                NSApp.activationPolicy() == .prohibited
            else { throw AgentRecord.invalid }
            room.spoken = true
            try room.receive()
            let outcome = try await SpokenBoard.run(panel: room)
            print("BOARD", try HTTPPlanner.json(outcome))
            fflush(stdout)
            return
        }
        try room.receive()
        let memory = room.reference == nil ? TaskMemory() : nil
        let live = CommandLine.arguments.contains("--cloud")
        var configuration = CloudSettings()
        configuration.shareWindow = room.pixels
        if let model = ProcessInfo.processInfo.environment["DIVE_CLOUD_MODEL"] { configuration.model = model }
        let timer = Stopwatch()
        var first = -1, revisions = 0, corrections = 0, confirmations = 0, modelName = "", log = [String]()
        while true {
            guard let goal = room.instruction, !goal.isEmpty, goal.count <= 1200 else { throw DiveError("需要当前目标") }
            room.instruction = nil
            var options = RunOptions(pace: .fast, requireEveryStep: true, requiredScope: room.scope, memory: memory)
            if live, CommandLine.arguments.contains("--paired-model") {
                let model = try PanelModel()
                modelName = model.planner.options.model
                options.agent = AgentRun(model: model, memory: memory, overlapReview: true)
            } else if live {
                let planner = HTTPPlanner(options: try configuration.chatOptions(studio: false, goal: goal))
                modelName = configuration.resolvedModel(goal: goal)
                options.agent = AgentRun(model: planner, memory: memory, overlapReview: true, reference: room.reference)
                options.planner = planner
            }
            pilot.submit(goal, to: room, options: options)
            while pilot.active && timer.ms < 110_000 {
                if first < 0, let time = pilot.firstActionMS { first = time }
                if room.instruction != nil && pilot.steps > 0 && !pilot.receipts.isEmpty { break }
                if let prompt = pilot.approval {
                    guard !prompt.grouped,
                        (room.view.inputs?.contains(.scroll) == true && prompt.details.isEmpty
                            && ["向上滚动", "向下滚动"].contains(prompt.action))
                            || room.view.nodes.contains(where: {
                                prompt.details == $0.hint || prompt.details.hasPrefix($0.hint + "  ·  ")
                            })
                    else {
                        pilot.cancel("无法核对测试控件")
                        break
                    }
                    confirmations += 1
                    pilot.accept(prompt.id)
                }
                try await sleepMS(5)
            }
            if first < 0 { first = pilot.firstActionMS ?? -1 }
            revisions += pilot.replans
            log.append(contentsOf: pilot.receipts.map(\.text))
            if room.instruction == nil || corrections >= 1 || timer.ms >= 110_000 { break }
            corrections += 1
            pilot.cancel("收到新的目标")
        }
        if pilot.active { pilot.cancel("评测超时") }
        print(
            "RESULT",
            try HTTPPlanner.json([
                "verified": pilot.goalVerified, "status": pilot.status, "history": log, "model": modelName,
                "first": first,
                "elapsed": timer.ms, "replans": revisions, "corrections": corrections, "approvals": confirmations,
                "steps": room.changes,
            ]))
        fflush(stdout)
    }
}
#endif
