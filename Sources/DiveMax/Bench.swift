import Foundation

enum Bench {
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
