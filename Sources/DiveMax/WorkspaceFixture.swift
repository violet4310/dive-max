#if DEBUG
import AppKit

/// Keep source and destination in one normal AX tree. The fixture draws
/// plain static rows and supplies no source metadata to the planner.
@MainActor enum WorkspaceFixture {
    private static let width: CGFloat = 744
    static func install(_ page: NSView, sheet: [String]?, in window: NSPanel) throws {
        guard let sheet else {
            window.setContentSize(page.bounds.size)
            window.contentView = page
            return
        }
        let size = NSSize(width: width + 626, height: 720)
        let root = NSView(frame: NSRect(origin: .zero, size: size))
        window.setContentSize(size)
        window.contentView = root
        let title = NSTextField(labelWithString: "Source material")
        title.font = .systemFont(ofSize: 21, weight: .semibold)
        title.frame = NSRect(x: 22, y: size.height - 58, width: width - 44, height: 32)
        root.addSubview(title)
        for (i, line) in sheet.enumerated() {
            let label = NSTextField(labelWithString: line)
            label.font = .monospacedSystemFont(ofSize: 12.5, weight: i == 0 ? .semibold : .regular)
            label.lineBreakMode = .byClipping
            label.maximumNumberOfLines = 1
            let maxWidth = width - 42
            guard label.intrinsicContentSize.width <= maxWidth else { throw DiveError("测试资料超出可见区域") }
            label.frame = NSRect(x: 22, y: size.height - 96 - CGFloat(i) * 31, width: maxWidth, height: 21)
            label.drawsBackground = i.isMultiple(of: 2)
            label.backgroundColor = NSColor.controlBackgroundColor
            root.addSubview(label)
        }
        page.frame = NSRect(x: width, y: 0, width: size.width - width, height: size.height)
        root.addSubview(page)
    }

    static func check(_ sheet: [String]?, in page: AXPage) throws -> Int {
        guard let sheet else { return 0 }
        let labels = page.nodes.filter { $0.kind == .label }.sorted { $0.frame.minY < $1.frame.minY }
        guard labels.filter({ sheet.contains($0.label) }).map(\.label) == sheet else {
            throw DiveError("未能在同一窗口逐行读到全部资料")
        }
        return sheet.count
    }
}
#endif
