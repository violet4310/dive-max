import AppKit
import AVFoundation

@main
struct Entry {
    @MainActor static func main() {
        let args = CommandLine.arguments
        if args.contains("--doctor") {
            print(Access().summary)
            return
        }
        let app = NSApplication.shared
        if args.contains("--bench") {
            app.setActivationPolicy(.prohibited)
            Task {
                await Bench.local()
                exit(0)
            }
            app.run()
            return
        }
        #if DEBUG
        if args.contains("--choice-profile") && args.contains("--cloud") {
            app.setActivationPolicy(.prohibited)
            Task {
                do {
                    try await ChoiceProfile.run(reverse: args.contains("--reverse"))
                    exit(0)
                } catch {
                    print(error.localizedDescription)
                    exit(1)
                }
            }
            app.run()
            return
        }
        if args.contains("--render-trial") || args.contains("--visual-trial") || args.contains("--board-trial") {
            app.setActivationPolicy(.prohibited)
            Task {
                do {
                    if args.contains("--board-trial") {
                        try await WebTrial.run()
                    } else {
                        try await ChangingScreen.visualTrial()
                    }
                    exit(0)
                } catch {
                    print(error.localizedDescription)
                    exit(1)
                }
            }
            app.run()
            return
        }
        if args.contains("--changing-screen") {
            app.setActivationPolicy(.prohibited)
            Task {
                do {
                    try await ChangingScreen.run(
                        reverse: args.contains("--red-to-blue"), release: args.contains("--release"))
                    exit(0)
                } catch {
                    print(error.localizedDescription)
                    exit(1)
                }
            }
            app.run()
            return
        }
        if args.contains("--panel-check") {
            app.setActivationPolicy(.prohibited)
            Task {
                do {
                    try await PanelTrial.run()
                    exit(0)
                } catch {
                    print("FAIL", error.localizedDescription)
                    exit(1)
                }
            }
            app.run()
            return
        }
        if args.contains("--workflow-check") {
            app.setActivationPolicy(.prohibited)
            Task {
                do {
                    try await TaskBoard.run(cloud: args.contains("--cloud"), inspect: args.contains("--inspect"))
                    exit(0)
                } catch {
                    print("FAIL", error.localizedDescription)
                    exit(1)
                }
            }
            app.run()
            return
        }
        if args.contains("--duplex-check") {
            app.setActivationPolicy(.prohibited)
            Task {
                do {
                    if args.contains("--speech-profile") {
                        try await SpeechProfile.run()
                    } else if args.contains("--asr-check") {
                        try await DuplexCheck.asr()
                    } else if args.contains("--resume") {
                        try await DuplexCheck.runResume()
                    } else if args.contains("--bookmark") {
                        try await DuplexCheck.runBookmark()
                    } else if args.contains("--history") {
                        try await DuplexCheck.runHistory()
                    } else {
                        try await DuplexCheck.run(
                            port: UInt16(args.last ?? ""), interrupt: args.contains("--interrupt"))
                    }
                    exit(0)
                } catch {
                    print("FAIL", error.localizedDescription)
                    exit(1)
                }
            }
            app.run()
            return
        }
        if args.contains("--api-check"), #available(macOS 26.0, *) {
            app.setActivationPolicy(.prohibited)
            Task {
                do {
                    if args.contains("--voice-clicks") {
                        try await LiveCheck.clickVoice(port: nil)
                    } else if args.contains("--follow-up") {
                        try await LiveCheck.followUp(port: nil)
                    } else {
                        try await LiveCheck.remote(voice: args.contains("--voice"))
                    }
                    exit(0)
                } catch {
                    print(error.localizedDescription)
                    exit(1)
                }
            }
            app.run()
            return
        }
        if args.contains("--live-check"), let port = UInt16(args.last ?? ""), #available(macOS 26.0, *) {
            app.setActivationPolicy(.prohibited)
            Task {
                do {
                    try await LiveCheck.run(port: port)
                    exit(0)
                } catch {
                    print(error.localizedDescription)
                    exit(1)
                }
            }
            app.run()
            return
        }
        if args.contains("--endpoint-check"), let value = args.last, let port = UInt16(value) {
            app.setActivationPolicy(.prohibited)
            Task {
                do {
                    try await Probe.endpoint(port)
                    exit(0)
                } catch {
                    print(error.localizedDescription)
                    exit(1)
                }
            }
            app.run()
            return
        }
        if args.contains("--render-web"), let name = args.last {
            app.setActivationPolicy(.prohibited)
            do {
                try WebFilm.render(name: name)
                exit(0)
            } catch {
                print(error.localizedDescription)
                exit(1)
            }
        }
        if args.contains("--walkthrough"), let path = args.last, #available(macOS 26.0, *) {
            app.setActivationPolicy(.prohibited)
            Task {
                do {
                    try await Walkthrough().capture(in: URL(fileURLWithPath: path))
                    exit(0)
                } catch {
                    print(error.localizedDescription)
                    exit(1)
                }
            }
            app.run()
            return
        }
        if args.contains("--render") {
            app.setActivationPolicy(.prohibited)
            Task {
                do {
                    try await Preview.render()
                    exit(0)
                } catch {
                    print(error)
                    exit(1)
                }
            }
            app.run()
            return
        }
        if args.contains("--ocr-bench") {
            app.setActivationPolicy(.prohibited)
            Task {
                do {
                    try await Probe.textBench()
                    exit(0)
                } catch {
                    print(error)
                    exit(1)
                }
            }
            app.run()
            return
        }
        if args.contains("--arena-check") || args.contains("--voice-trial-check") {
            app.setActivationPolicy(.prohibited)
            Task {
                do {
                    if args.contains("--voice-trial-check") {
                        try await ArenaCheck.voiceTrial()
                    } else {
                        try await ArenaCheck.run()
                    }
                    exit(0)
                } catch {
                    print(error.localizedDescription, (error as NSError).userInfo)
                    exit(1)
                }
            }
            app.run()
            return
        }
        if Array(args.dropFirst()) == ["--present-board"] {
            let host = BoardDisplay()
            app.setActivationPolicy(.regular)
            app.delegate = host
            withExtendedLifetime(host) { app.run() }
            return
        }
        if args.contains("--fixture") {
            app.setActivationPolicy(.prohibited)
            let fixture = Probe()
            fixture.show()
            withExtendedLifetime(fixture) { app.run() }
            return
        }
        if args.contains("--probe") {
            app.setActivationPolicy(.prohibited)
            Task {
                do {
                    try await Probe.run(vision: args.contains("--vision"), edit: args.contains("--edit"))
                    exit(0)
                } catch {
                    print("FAIL", error.localizedDescription)
                    exit(1)
                }
            }
            app.run()
            return
        }
        #endif
        app.setActivationPolicy(args.contains("--ui-check") ? .prohibited : .regular)
        let delegate = DiveApp()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}
