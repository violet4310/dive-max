#if DEBUG
import AppKit

/// A process-local benchmark. It observes only the child test panel and never
/// clicks, submits model requests, or retains captured pixels on disk.
@MainActor
enum FrameProbe {
    private static let labels = ["天鹅", "仙女", "双子", "猎户", "水瓶"]
    private static let presets = [
        "A": [122, 215, 85, 277, 184],
        "B": [280, 125, 89, 168, 235],
        "C": [152, 122, 267, 87, 186],
    ]
    static func populate(_ panel: NSPanel, layout: String) {
        guard let heights = presets[layout] else { return }
        panel.title = "Dive Max · chart \(layout)"
        panel.setContentSize(NSSize(width: 880, height: 510))
        panel.center()
        panel.backgroundColor = NSColor(calibratedWhite: 0.07, alpha: 1)
        for (i, height) in heights.enumerated() {
            let mid = 108 + i * 166
            let bar = NSView(frame: NSRect(x: mid - 31, y: 140, width: 62, height: height))
            bar.wantsLayer = true
            bar.layer?.backgroundColor =
                NSColor(
                    calibratedRed: i % 2 == 0 ? 0.05 : 0.96, green: 0.75, blue: 0.72, alpha: 1
                ).cgColor
            bar.layer?.cornerRadius = 5
            panel.contentView?.addSubview(bar)
            let item = NSButton(title: labels[i], target: nil, action: nil)
            item.bezelStyle = .regularSquare
            item.frame = NSRect(x: mid - 60, y: 74, width: 120, height: 49)
            panel.contentView?.addSubview(item)
        }
    }

    static func check(_ desktop: Desktop, child: Process, layout: String) async throws {
        guard let heights = presets[layout], child.isRunning, desktop.app?.isActive == false,
            AXReader.text(try AXReader.root(child.processIdentifier).window, kAXTitleAttribute)
                == "Dive Max · chart \(layout)"
        else { throw DiveError("Expected an isolated chart panel") }
        let clock = Stopwatch()
        let scene = try await desktop.observe(vision: .none, image: true)
        let capture = clock.ms
        guard scene.nodes.filter({ $0.kind == .button }).count == heights.count,
            let high = try BarSelection.find(in: scene, tallest: true),
            let i = labels.firstIndex(of: high.label), heights[i] == heights.max()
        else { throw DiveError("Chart maximum mismatch") }
        let decision = clock.ms
        let latest = try await desktop.observe(vision: .none, image: true)
        if latest.revision != scene.revision {
            guard try BarSelection.remeasured("#\(high.id)", tallest: true, before: scene, current: latest)
            else { throw DiveError("Re-measurement failed") }
        }
        guard latest.scope == scene.scope, latest.nodes == scene.nodes,
            latest.image == scene.image, scene.image != nil,
            let low = try BarSelection.find(in: latest, tallest: false),
            let j = labels.firstIndex(of: low.label), heights[j] == heights.min()
        else { throw DiveError("Chart recheck or minimum mismatch") }
        print(
            "PASS · chart", layout, "capture", capture, "max", decision, "recheck and min", clock.ms, "ms",
            "resumed", latest.captureResumed)
    }
}
#endif
