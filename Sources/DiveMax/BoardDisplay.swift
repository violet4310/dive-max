#if DEBUG
import AppKit

/// Opt-in manual comparison only. The normal workflow still creates a
/// non-activating test window and never brings another application forward.
/// No microphone, screen capture, input injection or assistant integration.
@MainActor final class BoardDisplay: NSObject, NSApplicationDelegate {
    private let panel = NSPanel(contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: false)
    private var covers = [NSWindow]()

    func applicationDidFinishLaunching(_ notice: Notification) {
        guard ProcessInfo.processInfo.environment["CU_EVAL_TASK"]?.isEmpty == false,
            let main = NSScreen.main
        else { exit(2) }
        // Keep unrelated windows out of the task, including other displays.
        // Users can still switch applications, close this window or quit.
        for screen in NSScreen.screens {
            let cover = NSWindow(
                contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false, screen: screen)
            cover.setFrame(screen.frame, display: false)
            cover.isReleasedWhenClosed = false
            cover.backgroundColor = NSColor(srgbRed: 0.08, green: 0.17, blue: 0.19, alpha: 1)
            cover.orderFront(nil)
            covers.append(cover)
        }
        let menu = NSMenu()
        let item = menu.addItem(withTitle: "", action: nil, keyEquivalent: "")
        let options = NSMenu()
        options.addItem(withTitle: "退出本轮对照", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        item.submenu = options
        NSApp.mainMenu = menu
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        NotificationCenter.default.addObserver(
            self, selector: #selector(close(_:)), name: NSWindow.willCloseNotification, object: panel)
        guard TaskBoard.mount(panel, presentingOn: main) else { exit(2) }
    }

    @objc private func close(_ note: Notification) { NSApp.terminate(nil) }

    func applicationDidChangeScreenParameters(_ notice: Notification) {
        // Do not continue measuring after a display layout change.
        close(notice)
    }
}
#endif
