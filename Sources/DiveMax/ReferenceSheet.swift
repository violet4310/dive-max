import SwiftUI

/// Read the explicitly chosen app without activating it. The complete
/// candidate list lives only in this sheet, never in a model prompt.
struct ReferenceSheet: View {
    @ObservedObject var desk: Workbench
    let target: NSRunningApplication
    let confirm: (ReferenceRequest) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var source: NSRunningApplication?
    @State private var rows = [String]()
    @State private var selected = Set<Int>()
    @State private var goal = ""
    @State private var issue = ""
    @State private var loading = false
    @State private var window = ""
    @State private var revision = UUID()
    @State private var read: Task<Void, Never>?

    private var sourceTitle: String {
        #if DEBUG
        if target == NSRunningApplication.current { return "排期表 · 示例" }
        #endif
        return source?.localizedName ?? "选择只读来源"
    }
    private var destinationTitle: String {
        #if DEBUG
        if target == NSRunningApplication.current { return "清单 · 示例" }
        #endif
        return target.localizedName ?? "目标窗口"
    }

    private var selection: ReferenceText? {
        try? ReferenceText(rows, selected: selected)
    }

    private func reset() {
        read?.cancel()
        read = nil
        revision = UUID()
        rows = []
        selected = []
        window = ""
        issue = ""
        loading = false
    }

    @MainActor private func load(_ app: NSRunningApplication) {
        reset()
        source = app
        guard Desktop.allowed(app), !app.isTerminated, app != target else {
            issue = "无法读取这个应用"
            return
        }
        loading = true
        let token = revision
        let pid = app.processIdentifier
        let destination = target.processIdentifier
        read = Task { @MainActor in
            do {
                let (choices, scope) = try await Task.detached(priority: .userInitiated) {
                    let page = try AXReader.scan(pid)
                    guard !page.privateFields, !page.truncated else {
                        throw DiveError("来源窗口含受保护的输入或信息不完整，请换一个窗口")
                    }
                    let available = ReferenceText.candidates(page.nodes)
                    guard !available.isEmpty else {
                        throw DiveError("未读到可引用的静态文字或开关，未读取输入框的内容")
                    }
                    let output = try AXReader.root(destination)
                    return (available, output.scope)
                }.value
                try Task.checkCancellation()
                guard token == revision, !app.isTerminated, desk.target == target else { throw CancellationError() }
                rows = choices
                window = scope
            } catch {
                if revision == token && !Task.isCancelled { issue = error.localizedDescription }
            }
            if revision == token { loading = false }
        }
    }

    private func submit() {
        guard let selection, desk.target == target, !target.isTerminated,
            !window.isEmpty, !goal.trimmed.isEmpty, !Policy.sensitive(goal)
        else {
            issue = "请检查资料、任务和目标应用是否有效"
            return
        }
        confirm(ReferenceRequest(goal: goal, text: selection, scope: window))
        dismiss()
    }

    #if DEBUG
    static func sample(desk: Workbench) -> Self {
        var sheet = Self(desk: desk, target: NSRunningApplication.current, confirm: { _ in })
        sheet._rows = State(initialValue: [
            "本周排期  ·  周四", "仓库 / 项目 / 计划 / 实到", "海盐 / 纸箱 / 14 / 12", "云岭 / 胶带 / 8 / 8", "[off] 资料待核对", "[on] 复查清单",
        ])
        sheet._selected = State(initialValue: [1, 2, 3])
        return sheet
    }
    #endif

    var body: some View {
        let excerpt = selection
        let count = selected.reduce(0) { $0 + (rows.indices.contains($1) ? rows[$1].count : 0) }
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Image(systemName: "doc.on.doc").foregroundStyle(Color.mintLight)
                Text("引用其他窗口的文字").font(.headline)
                Spacer()
                Button("取消") { dismiss() }.buttonStyle(QuietButton()).keyboardShortcut(.cancelAction)
            }
            Text("选择来源时在本机读取一次。只有你勾选的文字会随本次任务发给胜算云。勾选前请检查隐私。")
                .font(.callout).foregroundStyle(Color.soft).fixedSize(horizontal: false, vertical: true)
            HStack {
                Menu(sourceTitle) {
                    ForEach(desk.running.filter { $0 != target && Desktop.allowed($0) }, id: \.processIdentifier) {
                        app in
                        Button(app.localizedName ?? "App") { load(app) }
                    }
                    Divider()
                    Button("刷新应用列表") { desk.refresh() }
                }.menuStyle(.borderlessButton).fixedSize().frame(maxWidth: 200, alignment: .leading)
                if let source {
                    Button {
                        load(source)
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .buttonStyle(.plain).help("重新读取，清除已有勾选")
                }
                Spacer()
                Image(systemName: "arrow.right").foregroundStyle(Color.soft)
                Text("仅操作 " + destinationTitle).lineLimit(1)
            }
            Group {
                if loading {
                    ProgressView("读取可用文字").controlSize(.small)
                } else if rows.isEmpty {
                    Text(issue.isEmpty ? "选择来源后，在这里勾选要引用的行" : issue)
                        .multilineTextAlignment(.center).foregroundStyle(Color.soft)
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 9) {
                            ForEach(Array(rows.enumerated()), id: \.offset) { i, line in
                                Toggle(
                                    isOn: Binding(
                                        get: { selected.contains(i) },
                                        set: { checked in
                                            issue = ""
                                            if checked { selected.insert(i) } else { selected.remove(i) }
                                        })
                                ) {
                                    Text(verbatim: line).font(.system(size: 13)).fixedSize(
                                        horizontal: false, vertical: true)
                                }.toggleStyle(.checkbox)
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }.frame(maxWidth: .infinity, minHeight: 205, maxHeight: 270).padding(14)
                .background(.black.opacity(0.20), in: RoundedRectangle(cornerRadius: 10))
            HStack {
                Text("已选 \(selected.count)/\(ReferenceText.limit) 行 · \(count)/\(ReferenceText.characters) 字")
                if selected.isEmpty && !rows.isEmpty && rows.count <= ReferenceText.limit {
                    Button("全选") {
                        selected = Set(rows.indices)
                        issue = ""
                    }.buttonStyle(.plain).foregroundStyle(Color.mintLight)
                } else if !selected.isEmpty {
                    Button("清空") {
                        selected = []
                        issue = ""
                    }.buttonStyle(.plain).foregroundStyle(Color.mintLight)
                }
                Spacer()
                if !issue.isEmpty && !rows.isEmpty {
                    Text(issue).foregroundStyle(.orange)
                } else if !selected.isEmpty && excerpt == nil {
                    Text("请减少选择并检查敏感内容").foregroundStyle(.orange)
                } else if excerpt?.ledger != nil {
                    Label("可核对列合计", systemImage: "sum").foregroundStyle(Color.mintLight)
                } else if excerpt?.numericTable == true {
                    Text("无法核对列合计").foregroundStyle(.orange)
                }
            }.font(.caption).foregroundStyle(Color.soft)
            TextField("例如，按资料里的数量核对目标窗口中的清单", text: $goal, axis: .vertical)
                .lineLimit(2...4).textFieldStyle(.plain).padding(10).background(
                    Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 9))
            HStack {
                Text(desk.preview ? "只预览下一步" : "执行时逐步确认").foregroundStyle(Color.soft)
                Spacer()
                Button(desk.preview ? "发送所选文字并预览" : "发送所选文字并执行", action: submit)
                    .buttonStyle(QuietButton(accent: true))
                    .disabled(excerpt == nil || goal.trimmed.isEmpty || loading || Policy.sensitive(goal))
            }
        }
        .padding(22).frame(width: 520).background(Color.night).environment(\.colorScheme, .dark)
        .onAppear { goal = desk.draft }
        .onDisappear {
            reset()
            goal = ""
        }
    }
}
