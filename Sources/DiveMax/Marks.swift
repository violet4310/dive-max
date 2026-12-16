import AppKit
import Combine
import SwiftUI

@MainActor
final class Marks {
    private var windows = [NSPanel]()
    private var dismiss: Task<Void, Never>?
    private var changes: AnyCancellable?

    // No polling or observation of another application's controls.
    // While a mark is visible, any change of owner, Space or display
    // geometry invalidates the coordinates.
    func bind(
        _ pid: pid_t, workspace: NotificationCenter = NSWorkspace.shared.notificationCenter,
        displays: NotificationCenter = .default
    ) {
        changes = workspace.publisher(for: NSWorkspace.didActivateApplicationNotification)
            .filter { notice in
                let active = notice.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                guard let next = active?.processIdentifier, next > 0 else { return true }
                return next != pid
            }
            .merge(
                with: workspace.publisher(for: NSWorkspace.activeSpaceDidChangeNotification),
                displays.publisher(for: NSApplication.didChangeScreenParametersNotification)
            )
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.clear() }
    }

    #if DEBUG
    var watching: Bool { changes != nil }
    #endif

    static func native(_ r: CGRect, primaryHeight: CGFloat) -> CGRect {
        CGRect(x: r.minX, y: primaryHeight - r.maxY, width: r.width, height: r.height)
    }

    func clear() {
        changes = nil
        dismiss?.cancel()
        dismiss = nil
        for panel in windows { panel.orderOut(nil) }
        windows.removeAll()
    }

    func show(_ nodes: [Node], numbered: Bool) {
        clear()
        guard let h = NSScreen.screens.first?.frame.height else { return }
        for screen in NSScreen.screens {
            let bounds = screen.frame
            let here = nodes.filter { Self.native($0.frame, primaryHeight: h).intersects(bounds) }
            guard !here.isEmpty else { continue }
            let overlay = NSPanel(
                contentRect: bounds, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false,
                screen: screen)
            overlay.setFrame(bounds, display: false)
            overlay.ignoresMouseEvents = true
            overlay.hasShadow = false
            overlay.level = .statusBar
            overlay.isOpaque = false
            overlay.backgroundColor = .clear
            overlay.collectionBehavior = [.fullScreenAuxiliary, .ignoresCycle]
            overlay.isReleasedWhenClosed = false
            overlay.hidesOnDeactivate = false
            let origin = CGPoint(x: bounds.minX, y: h - bounds.maxY)
            overlay.contentView = NSHostingView(rootView: MarkerView(nodes: here, origin: origin, numbered: numbered))
            overlay.orderFrontRegardless()
            windows.append(overlay)
        }
    }

    func label(_ text: String, in window: CGRect, draft: Bool = false) throws {
        clear()
        guard let height = NSScreen.screens.first?.frame.height else { throw DiveError("未找到屏幕") }
        let target = Self.native(window, primaryHeight: height)
        let center = CGPoint(x: target.midX, y: target.midY)
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(center) }) else {
            throw DiveError("窗口中心在可见范围外")
        }
        let host = NSHostingView(rootView: CenterLabel(text: text, draft: draft))
        let size = host.fittingSize
        let frame = CGRect(
            x: center.x - size.width / 2, y: center.y - size.height / 2, width: size.width, height: size.height)
        present(host, frame: frame, screen: screen)
    }

    func point(_ spot: Spot, in window: CGRect) throws {
        clear()
        guard let height = NSScreen.screens.first?.frame.height else { throw DiveError("未找到屏幕") }
        let frame = Self.native(window, primaryHeight: height)
        let area = spot.frame(in: frame.size)
        let center = CGPoint(x: frame.minX + area.midX, y: frame.maxY - area.midY)
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(center) }) else {
            throw DiveError("标注位置在可见范围外")
        }
        let host = NSHostingView(rootView: SpotLayer(spot: spot))
        host.sizingOptions = []
        host.frame = CGRect(origin: .zero, size: frame.size)
        present(host, frame: frame, screen: screen)
    }

    private func present(_ host: NSView, frame: CGRect, screen: NSScreen) {
        let panel = NSPanel(
            contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false,
            screen: screen)
        panel.setFrame(frame, display: false)
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.hasShadow = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.ignoresMouseEvents = true
        panel.level = .statusBar
        panel.collectionBehavior = [.fullScreenAuxiliary, .ignoresCycle]
        panel.contentView = host
        panel.orderFrontRegardless()
        windows.append(panel)
    }

    func linger(_ ms: Int) {
        dismiss?.cancel()
        dismiss = Task { [weak self] in
            do { try await sleepMS(ms) } catch { return }
            self?.clear()
        }
    }
}

private struct MarkerView: View {
    let nodes: [Node]
    let origin: CGPoint
    let numbered: Bool
    @State private var appeared = false

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .topLeading) {
                ForEach(nodes) { node in
                    let frame = node.frame.offsetBy(dx: -origin.x, dy: -origin.y)
                    let tone = Color(red: 0.15, green: 0.91, blue: 0.84)
                    if !numbered {
                        RoundedRectangle(cornerRadius: 10)
                            .fill(tone.opacity(0.09)).overlay(
                                RoundedRectangle(cornerRadius: 10).strokeBorder(tone, lineWidth: 3)
                            )
                            .frame(width: frame.width + 12, height: frame.height + 12)
                            .shadow(color: tone.opacity(0.62), radius: 6)
                            .scaleEffect(appeared ? 1 : 1.12)
                            .position(x: frame.midX, y: frame.midY)
                    }
                    HStack(spacing: 5) {
                        if !numbered { Image(systemName: "cursorarrow.rays") }
                        Text(numbered ? "\(node.id)" : node.label.brief(24))
                    }
                    .font(.system(size: numbered ? 12 : 14, weight: .bold, design: .rounded))
                    .foregroundStyle(Color(red: 0.03, green: 0.10, blue: 0.17))
                    .padding(.horizontal, numbered ? 5 : 10).padding(.vertical, numbered ? 2 : 6)
                    .background(tone, in: Capsule()).shadow(color: .black.opacity(0.4), radius: 2)
                    .position(
                        x: min(max(frame.minX + 8, numbered ? 14 : 100), geo.size.width - (numbered ? 14 : 100)),
                        y: min(max(frame.minY - (numbered ? 0 : 22), 16), geo.size.height - 16))
                }
            }.frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
        }.onAppear { withAnimation(.easeOut(duration: 0.16)) { appeared = true } }
    }
}

struct CenterLabel: View {
    let text: String
    var draft = false
    var body: some View {
        HStack(spacing: 10) {
            DiveGlyph().fill(Color.mintLight).frame(width: 21, height: 21)
            if draft {
                Text("候选").font(.system(size: 11, weight: .bold)).foregroundStyle(Color.orange)
            }
            Text(text).font(.system(size: 19, weight: .semibold, design: .rounded))
                .foregroundStyle(.white).lineLimit(3).multilineTextAlignment(.leading)
                .frame(
                    width: min(
                        392,
                        max(
                            40,
                            ceil(
                                (text as NSString).size(withAttributes: [
                                    .font: NSFont.systemFont(ofSize: 19, weight: .semibold)
                                ]).width) + 6))
                )
                .fixedSize(horizontal: false, vertical: true)
        }
        .fixedSize().padding(.horizontal, 18).padding(.vertical, 14)
        .background(Color.night, in: RoundedRectangle(cornerRadius: 15))
        .overlay(RoundedRectangle(cornerRadius: 15).stroke(Color.mintLight, lineWidth: 1.4))
        .padding(3)
    }
}
