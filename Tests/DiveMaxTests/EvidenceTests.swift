import CoreGraphics
import Foundation
import Testing
@testable import DiveMax

@Test func contextSelectionPreservesVisualAndCompoundQualifiers() {
    for (text, expected) in [
        ("我想选山峰，不对，改成海岸。只点最后说的地点", ChoiceEvidence.corrected("海岸")),
        ("请选周一，说错了，改选周五", .corrected("周五")),
        ("帮我选柠檬，不对，换成西瓜。", .corrected("西瓜")),
        ("我想坐火车，请选对应的方式", .labels),
        ("我想找水路，请选图中对应的交通工具", .window),
        ("请帮我选中最高的柱子下方的按钮", .bars(tallest: true)),
        ("请选最矮柱底部的选项", .bars(tallest: false)),
        ("Please choose the button under the shortest bar", .bars(tallest: false)),
        ("选中第二高的柱子下方的按钮", .window),
        ("选中最矮的绿色柱子下方的按钮", .window),
        ("请选周一，不对，改成周五或者周六", .window),
    ] {
        #expect(ChoiceEvidence.route(text) == expected, "\(text)")
    }
    for text in ["不要选中任何选项", "只选春天然后提交", "最高的按钮是哪个？", "请选中密码", "请帮我选所有按钮并确认"] {
        #expect(ChoiceEvidence.route(text) == nil)
    }
}

@Test func lastNameMustBeAnExactUniqueControl() async throws {
    let decision = ChoiceEvidence.corrected("海岸")
    let sea = Node(id: 2, label: "海岸", kind: .button)
    var scene = Scene(scope: "poster", nodes: [Node(id: 1, label: "海岸线", kind: .button), sea])
    #expect(try await decision.proposal(in: scene)?.step == Intent(.click, "#2"))
    scene.truncated = true
    await #expect(throws: DiveError.self) { try await decision.proposal(in: scene) }
    scene.truncated = false
    scene.nodes.removeLast()
    await #expect(throws: DiveError.self) { try await decision.proposal(in: scene) }
    scene.nodes += [sea, Node(id: 3, label: "海岸", kind: .toggle)]
    await #expect(throws: DiveError.self) { try await decision.proposal(in: scene) }
}

@Test @MainActor func correctionStillNeedsARealReviewWithoutARequest() async throws {
    let board = Studio(sandbox: false), p = Pilot()
    let http = HTTPPlanner(options: ModelOptions(endpoint: "invalid", shareImage: true))
    let text = "我想选雪山，不对，换成海岸。只点最后说的地点"
    p.submit(text, to: board, options: .init(pace: .fast, planner: http))
    try await waitUntil { p.approval != nil || !p.active }
    let request = try #require(p.approval)
    #expect(request.details == "#2 海岸" && request.reason.contains("最后") && p.steps == 0)
    p.accept(request.id)
    try await waitUntil { !p.active }
    #expect(p.steps == 1 && board.poster.place == .sea)
}

/// Build labelled bars from pixels alone. Offset display, different hues,
/// both themes, arbitrary order, thumbnail resampling and JPEG quantization.
func plot(
    _ lengths: [Int], scale: Int = 1, light: Bool = false, uneven: Bool = false, stacked: Bool = false,
    blush: CGFloat? = nil
) throws
    -> Scene
{
    let width = lengths.count * 90 + 50, height = 360
    let stride = width * scale * 4
    let ctx = try #require(
        CGContext(
            data: nil, width: width * scale, height: height * scale,
            bitsPerComponent: 8, bytesPerRow: stride, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    ctx.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
    ctx.setFillColor(gray: blush != nil ? 1 : (light ? 0.95 : 0.05), alpha: 1)
    ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
    let bounds = CGRect(x: -1400, y: 91, width: width, height: height)
    var nodes: [Node] = []
    for (i, length) in lengths.enumerated() {
        let center = 70 + i * 90
        ctx.setFillColor(red: i % 2 == 0 ? 0.05 : 0.91, green: 0.55, blue: 0.77, alpha: 1)
        if let blush {
            ctx.setFillColor(red: 1 - blush * 0.12, green: 1 - blush * 0.85, blue: 1 - blush, alpha: 1)
        }
        ctx.addPath(
            CGPath(
                roundedRect: CGRect(x: center - 17, y: uneven && i == 0 ? 114 : 88, width: 34, height: length),
                cornerWidth: 4, cornerHeight: 4, transform: nil))
        ctx.fillPath()
        if stacked, i == 0 {
            ctx.setFillColor(red: 0.94, green: 0.32, blue: 0.17, alpha: 1)
            ctx.fill(CGRect(x: center - 17, y: 88 + length / 2, width: 34, height: length / 2))
        }
        let box = CGRect(x: center - 37, y: height - 78, width: 74, height: 40)
        nodes.append(
            Node(
                id: i + 11, label: "Option \(i)", kind: .button,
                frame: box.offsetBy(dx: bounds.minX, dy: bounds.minY)))
    }
    let image = try #require(ctx.makeImage())
    let encoded = try #require(Frame(image: image, number: 1, stamp: 0, digest: 0).jpeg())
    return Scene(scope: "foreign", nodes: Array(nodes.reversed()), image: encoded, bounds: bounds)
}

@Test func ranksVisibleBarsAndOnlyProposesNativeButtonIDs() async throws {
    for count in [3, 5, 8, 12] {
        for index in 0..<count {
            var lengths = (0..<count).map { 85 + ($0 * 11) % 70 }
            lengths[index] = 210
            lengths[(index + 1) % count] = 35
            let scene = try plot(lengths, scale: index % 3 + 1, light: index % 2 == 0)
            let high = try await ChoiceEvidence.bars(tallest: true).proposal(in: scene)
            let low = try await ChoiceEvidence.bars(tallest: false).proposal(in: scene)
            #expect(high?.step == Intent(.click, "#\(index + 11)"))
            #expect(low?.step == Intent(.click, "#\((index+1)%count + 11)"))
        }
    }
}

@Test func stackedBarsCannotBeMeasuredAsTheirBottomSegment() throws {
    for scale in 1...3 {
        let scene = try plot([210, 165, 125], scale: scale, light: scale == 2, stacked: true)
        #expect(try BarSelection.find(in: scene, tallest: true) == nil)
        #expect(try BarSelection.find(in: scene, tallest: false) == nil)
    }
}

@Test func missingTiedOrMisalignedBarsFailClosed() async throws {
    let find = ChoiceEvidence.bars(tallest: true)
    for lengths in [[81, 81, 36], [126, 125, 85, 60]] {
        let scene = try plot(lengths)
        await #expect(throws: DiveError.self) { try await find.proposal(in: scene) }
    }
    var scene = try plot([48, 78, 166], uneven: true)
    #expect(try await find.proposal(in: scene) == nil)
    scene = try plot([72, 0, 118, 51])
    #expect(try await find.proposal(in: scene) == nil)
    scene = try plot([65, 133, 98])
    scene.nodes[1].frame.origin.x += 51
    #expect(try await find.proposal(in: scene) == nil)
    scene.image = nil
    await #expect(throws: DiveError.self) { try await find.proposal(in: scene) }
}

@Test func captureRetriesOnlyForMissingWindowsAndRechecksIdentity() async throws {
    var reads = 0, checks = 0
    let id = try await WindowLookup.unique(validate: { checks += 1 }) {
        reads += 1
        return reads == 3 ? [46] : []
    }
    #expect(id == 46 && reads == 3 && checks == 3)
    reads = 0
    await #expect(throws: DiveError.self) {
        try await WindowLookup.unique(validate: {}) {
            reads += 1
            return [1, 2]
        }
    }
    #expect(reads == 1)
    reads = 0
    await #expect(throws: DiveError.self) {
        try await WindowLookup.unique(validate: { throw DiveError("changed") }) {
            reads += 1
            return [Int]()
        }
    }
    #expect(reads == 1)
}

@Test func largeJPEGRankingResistsSmallColorDifferencesAndTies() throws {
    for count in [5, 8] {
        let scale = count == 5 ? 3 : 2
        for i in 0..<count {
            var heights = (0..<count).map { 90 + 7 * $0 }
            heights[i] = 202
            heights[(i + 2) % count] = 42
            let scene = try plot(heights, scale: scale, blush: 0.25)
            #expect(try BarSelection.find(in: scene, tallest: true)?.id == i + 11)
            #expect(try BarSelection.find(in: scene, tallest: false)?.id == (i + 2) % count + 11)
        }
    }
    let faint = try plot([105, 200, 62, 101, 76], scale: 3, blush: 0.12)
    #expect(try BarSelection.find(in: faint, tallest: true) == nil)
    var tiny = try plot([105, 200, 62, 101, 76], scale: 3)
    tiny.nodes[2].frame.size = CGSize(width: 10, height: 7)
    #expect(try BarSelection.find(in: tiny, tallest: true) == nil)
    for pair in [[175, 176, 132, 59, 104], [218, 218, 92, 65, 141]] {
        let tied = try plot(pair, scale: 3)
        #expect(throws: DiveError.self) { try BarSelection.find(in: tied, tallest: true) }
    }
}
