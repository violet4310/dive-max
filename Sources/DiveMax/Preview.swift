#if DEBUG
import SwiftUI

@MainActor
enum Preview {
    static func snapshot<V: View>(_ view: V, name: String, size: NSSize) async throws {
        let folder = URL(fileURLWithPath: ".build/previews")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size), styleMask: .borderless, backing: .buffered, defer: false
        )
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = NSColor(Color.night)
        let host = NSHostingView(rootView: view)
        host.sizingOptions = []
        host.frame = NSRect(origin: .zero, size: size)
        window.contentView = host
        window.setContentSize(size)
        window.displayIfNeeded()
        try await sleepMS(180)
        host.layoutSubtreeIfNeeded()
        host.display()
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else {
            throw DiveError("Unable to render")
        }
        host.cacheDisplay(in: host.bounds, to: rep)
        guard let png = rep.representation(using: .png, properties: [:]) else { throw DiveError("Invalid image") }
        try png.write(to: folder.appending(path: name + ".png"))
        print(name, rep.pixelsWide, rep.pixelsHigh, host.fittingSize)
        window.orderOut(nil)
    }
    static func render() async throws {
        let desk = Workbench(), folder = URL(fileURLWithPath: ".build/previews")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        desk.mode = .cloud
        let pilot = desk.pilot
        let view = WorkbenchView(desk: desk, pilot: pilot, voice: desk.voice)
        let panel = FloatingView(desk: desk, pilot: pilot, voice: desk.voice)
        try await snapshot(view, name: "launch", size: NSSize(width: 1020, height: 724))
        desk.pace = .fast
        desk.send(Studio.examples[0])
        while pilot.active { try await sleepMS(10) }
        try await snapshot(view, name: "edited", size: NSSize(width: 955, height: 690))
        try PosterArtwork.png(desk.studio.poster).write(to: folder.appending(path: "export.png"))
        desk.send("显示标签「潮汐」")
        while pilot.active { try await sleepMS(10) }
        guard desk.studio.caption == "潮汐" else { throw DiveError("未生成标签") }
        try await snapshot(view, name: "caption", size: NSSize(width: 955, height: 690))
        desk.stop()
        desk.switchTo(.desktop)
        desk.running = []
        desk.target = nil
        try await snapshot(view, name: "desktop", size: NSSize(width: 955, height: 690))
        // Exercise the shared monitor with an offline poster only. Never
        // enumerate a user's apps or open a media transport for this image.
        let monitor = Workbench(tab: .desktop)
        monitor.mode = .cloud
        monitor.cloud.shareWindow = true
        monitor.cloud.shareAudio = true
        monitor.cloud.indexFrames = true
        monitor.cloud.token = "fixture"
        let jpeg = try Frame.transmissionJPEG(monitor.studio.image())
        let preview = try DuplexSession(
            options: monitor.cloud.voiceOptions(studio: false), scope: "simulator",
            picture: LivePicture(testSource: { jpeg }), validate: {})
        monitor.bind(preview)
        preview.onStatus("界面预览 · 合成画布")
        preview.onFrame(jpeg, 1)
        try await snapshot(
            WorkbenchView(desk: monitor, pilot: monitor.pilot, voice: monitor.voice),
            name: "monitor", size: NSSize(width: 955, height: 690))
        monitor.stop()
        let material = Workbench(tab: .desktop)
        material.draft = "根据资料核对目标清单里的数量，其余项目保持原状"
        try await snapshot(
            ReferenceSheet.sample(desk: material), name: "reference", size: NSSize(width: 520, height: 530))
        try await snapshot(panel, name: "panel", size: NSSize(width: 410, height: 155))
        let sample = Studio(sandbox: false)
        desk.pilot.submit("点击海岸", to: sample, options: .init(pace: .fast, requireEveryStep: true))
        try await sleepMS(30)
        try await snapshot(panel, name: "review", size: NSSize(width: 410, height: 256))
        if let review = desk.pilot.approval {
            desk.pilot.accept(review.id)
            try await Bench.waitFor(desk.pilot)
            desk.lastCommand = "点击海岸"
            guard desk.pilot.reviewMS >= 100, desk.pilot.elapsed >= desk.pilot.reviewMS else {
                throw DiveError("确认计时未计入总计")
            }
            try await snapshot(view, name: "review-elapsed", size: NSSize(width: 955, height: 690))
            desk.lastCommand = ""
        } else {
            throw DiveError("确认预览未就绪")
        }
        desk.stop()
        try await snapshot(Preferences(desk: desk), name: "prefs", size: Preferences.windowSize)
        try await snapshot(
            Preferences(desk: desk, initialPage: 2), name: "cloud", size: Preferences.windowSize)
        desk.cloud.shareAudio = true
        desk.handsFree = true
        try await snapshot(
            Preferences(desk: desk, initialPage: 1), name: "continuous", size: Preferences.windowSize)
        desk.voice.simulateFollowUp = true
        desk.voice.begin(wake: { throw DiveError("仅预览") })
        try await snapshot(panel, name: "waiting", size: NSSize(width: 410, height: 155))
        desk.stop()
        desk.mode = .live
        try await snapshot(
            Preferences(desk: desk, initialPage: 2), name: "realtime", size: Preferences.windowSize)
        desk.mode = .service
        try await snapshot(
            Preferences(desk: desk, initialPage: 2), name: "streaming", size: Preferences.windowSize)
    }
}
#endif
