import Foundation

enum Bench {
    @MainActor static func semantic() async throws {
        let pilot = Pilot(), studio = Studio(), worker = MLXWorker()
        let options = RunOptions(pace: .fast, planner: LocalPlanner(worker: worker))
        do {
            let goals = ["我想把风景换成金黄色的沙漠", "哪里可以调整月亮，指给我就好", "给我看看海边的样子，然后把标题改为「潮汐」", "把海报恢复初始状态"]
            for (idx, goal) in goals.enumerated() {
                pilot.submit(goal, to: studio, options: options)
                try await waitFor(pilot)
                let success: Bool
                switch idx {
                case 0: success = studio.poster.place == .dune && pilot.steps == 1
                case 1: success = studio.marks == [5] && pilot.steps == 0
                case 2: success = studio.poster.place == .sea && pilot.steps == 4 && studio.poster.title == "潮汐"
                default: success = studio.poster == Poster() && pilot.steps == 1
                }
                print("model", idx + 1, await worker.lastRoute, pilot.status, "steps", pilot.steps, "ms", pilot.elapsed)
                if !success || pilot.receipts.last?.level == .failed {
                    throw DiveError("本机模型验收未通过，第 " + String(idx + 1) + " 项")
                }
            }
        } catch {
            await worker.stop()
            throw error
        }
        await worker.stop()
        print("PASS · local planner")
    }
    @MainActor static func waitFor(_ pilot: Pilot) async throws {
        let watch = Stopwatch()
        while pilot.active {
            if watch.ms > 55000 {
                pilot.cancel()
                throw DiveError("Run timed out")
            }
            try await sleepMS(10)
        }
    }

    @MainActor static func local() async {
        let pilot = Pilot(), studio = Studio()
        var samples = [Double]()
        var steps = 0
        for i in 0..<102 {
            let start = DispatchTime.now().uptimeNanoseconds
            let idx = i % 3
            pilot.submit(Studio.examples[idx], to: studio, options: RunOptions(pace: .fast))
            while pilot.active { await Task.yield() }
            let microseconds = Double(DispatchTime.now().uptimeNanoseconds - start) / 1000
            guard studio.poster.title == ["去看海", "风的形状", "雪线之上"][idx],
                studio.poster.place == [Poster.Place.sea, .dune, .peaks][idx],
                pilot.steps == (idx == 0 ? 4 : 5),
                pilot.receipts.allSatisfy({ $0.level == .verified })
            else {
                print("FAIL", i, pilot.status)
                exit(1)
            }
            if i >= 3 {
                samples.append(microseconds)
                steps += pilot.steps
            }
        }
        samples.sort()
        print("Studio · in-memory · 3 warmups · \(samples.count) goals · \(steps) verified actions")
        print(String(format: "p50 %.1f µs · p95 %.1f µs · max %.1f µs", samples[49], samples[94], samples.last!))
    }
}
