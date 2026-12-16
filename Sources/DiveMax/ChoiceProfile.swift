#if DEBUG
import SwiftUI

/// One optional batch of three short API calls. The built-in fixture contains
/// no user data and there is no surface on which to execute the reply.
@MainActor
enum ChoiceProfile {
    static func run(reverse: Bool) async throws {
        let labels = ["人行楼梯", "直达电梯", "自动扶梯", "无障碍坡道"]
        let goal = "我要到二十楼，请选能够垂直升降的选项"
        var scene = Scene(
            scope: "fixture",
            nodes: labels.enumerated().map {
                Node(
                    id: $0.offset + 1, label: $0.element, kind: .button,
                    frame: CGRect(x: 80 + $0.offset * 360, y: 494, width: 290, height: 80))
            })
        let renderer = ImageRenderer(
            content: VStack(spacing: 72) {
                Text("大厦导览").font(.system(size: 44, weight: .bold))
                HStack(spacing: 70) {
                    ForEach(labels, id: \.self) {
                        Text($0).font(.system(size: 28)).frame(width: 290, height: 80)
                            .background(Color.cyan.opacity(0.25)).cornerRadius(14)
                    }
                }
            }.frame(width: 1600, height: 960).foregroundStyle(.white).background(Color.indigo))
        guard let bitmap = renderer.cgImage,
            let jpeg = Frame(image: bitmap, number: 1, stamp: 0, digest: 0).jpeg()
        else { throw DiveError("测试图渲染失败") }
        let cloud = try CloudSettings().chatOptions(studio: true)
        let variants =
            reverse
            ? [(true, false), (false, true), (true, true)]
            : [(false, false), (true, true), (false, true)]
        for (image, reuse) in variants {
            scene.image = image ? jpeg : nil
            let api = HTTPPlanner(options: cloud)
            let request = try api.request(goal: goal, scene: scene, history: [])
            let pipe = ProposalStream(sharing: reuse ? Transport.cloud : nil)
            let timer = Stopwatch()
            let result = try await pipe.next(
                request: request, goal: goal, scene: scene, canBatch: true, format: .choice)
            let elapsed = timer.ms
            await pipe.shutdown()
            guard result == Intent(.click, "#2") else { throw DiveError("选项不符") }
            print(
                "PASS ·", image ? "image" : "text", reuse ? "pool" : "private",
                "bytes", request.httpBody?.count ?? 0, "validated", elapsed, "ms")
        }
    }
}
#endif
