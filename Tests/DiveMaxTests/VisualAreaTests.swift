import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import DiveMax

private func sampleAreas() throws -> (Frame, Scene) {
    let bounds = CGRect(x: -320, y: 40, width: 320, height: 200)
    let pen = try #require(
        CGContext(
            data: nil, width: 640, height: 400, bitsPerComponent: 8, bytesPerRow: 2560,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    pen.setFillColor(CGColor(gray: 1, alpha: 1))
    pen.fill(CGRect(x: 0, y: 0, width: 640, height: 400))
    pen.setFillColor(CGColor(gray: 0.1, alpha: 1))
    // A nonintersecting rectangle and a circle on a Retina-scale image.
    pen.fill(CGRect(x: 80, y: 220, width: 60, height: 60))
    pen.fillEllipse(in: CGRect(x: 340, y: 96, width: 52, height: 52))
    let frame = Frame(image: try #require(pen.makeImage()), number: 4, stamp: 0, digest: 1)
    var scene = Scene(scope: "demo", nodes: [], revision: "1", image: frame.jpeg(), bounds: bounds)
    scene.nodes = VisualAreas.targets(VisualAreas.detect(frame, in: bounds), in: scene)
    try #require(scene.nodes.count == 2)
    return (frame, scene)
}

@Test func detectedRegionsUseDisplayPointsAndOnlyCurrentPixels() throws {
    let (image, scene) = try sampleAreas()
    let bounds = try #require(scene.bounds)
    #expect(scene.nodes.allSatisfy { $0.visualArea })
    #expect(scene.nodes[0].frame.contains(CGPoint(x: -265, y: 115)))
    #expect(scene.nodes[1].frame.contains(CGPoint(x: -137, y: 179)))
    let guide = try #require(AreaGuide(in: scene))
    let key = try guide.jpeg(from: try #require(scene.image))
    let source = try #require(CGImageSourceCreateWithData(key as CFData, nil))
    let page = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
    #expect(page.width == 224 && page.height == 126)
    #expect(throws: DiveError.self) { _ = try guide.jpeg(from: Data([0])) }
    var resumed = image
    resumed.resumed = true
    #expect(VisualAreas.detect(resumed, in: bounds).isEmpty)
    #expect(VisualAreas.detect(image, in: .zero).isEmpty)
    #expect(VisualAreas.detect(image, in: .infinite).isEmpty)
}

@Test func candidateConstructionRejectsTruncatedOrAmbiguousImages() throws {
    var (_, page) = try sampleAreas()
    let rect = page.nodes[0].frame
    let duplicate = rect.offsetBy(dx: 10, dy: 10)
    let bounds = try #require(page.bounds)
    // A second pass must never attach a second set of addresses.
    #expect(VisualAreas.targets([rect], in: page).isEmpty)
    page.nodes = []
    #expect(VisualAreas.targets([rect, duplicate], in: page).isEmpty)
    let title = CGRect(x: bounds.minX + 100, y: bounds.minY + 8, width: 20, height: 20)
    #expect(VisualAreas.targets([title, rect.offsetBy(dx: 400, dy: 0)], in: page).isEmpty)
    var many = [CGRect]()
    for n in 0...24 {
        let x = bounds.minX + CGFloat(10 + (n % 10) * 24)
        let y = bounds.minY + CGFloat(50 + n / 10 * 32)
        many.append(CGRect(x: x, y: y, width: 15, height: 16))
    }
    #expect(VisualAreas.targets(many, in: page).isEmpty)
    #expect(VisualAreas.targets(Array(many.prefix(24)), in: page).count == 24)
    let base = page
    for kind in [Node.Kind.button, .label, .field, .number, .toggle, .vision] {
        page.nodes = [Node(id: 1, label: "不可覆盖", kind: kind, frame: rect)]
        #expect(VisualAreas.targets([rect], in: page).isEmpty)
    }
    page.nodes = [Node(id: 90, label: "末项", kind: .label)]
    #expect(VisualAreas.targets([rect], in: page).isEmpty)
    page = base
    page.truncated = true
    #expect(VisualAreas.targets([rect], in: page).isEmpty)
    page = base
    page.captureResumed = true
    #expect(VisualAreas.targets([rect], in: page).isEmpty)
    page = base
    page.image = nil
    #expect(VisualAreas.targets([rect], in: page).isEmpty)
    page = base
    page.revision = ""
    #expect(VisualAreas.targets([rect], in: page).isEmpty)
}

@Test func anAreaAlwaysNeedsAnExplicitApprovedID() throws {
    var config = CloudSettings()
    #expect(!config.allowVisualAreas)
    config.shareWindow = true
    config.allowVisualAreas = true
    config.shareWindow = false
    #expect(!config.allowVisualAreas)
    let (_, page) = try sampleAreas()
    let region = page.nodes[0]
    func review(_ value: String, model: Bool = true) -> Review {
        Policy.review(Intent(.click, value), target: region, viaModel: model, sandbox: false)
    }
    guard case .ask = review("#1"), case .deny = review("#1", model: false), case .deny = review(region.label)
    else {
        Issue.record("Every area needs exact binding and fresh approval")
        return
    }
    let approved = try AreaReview(##"{"selectable":["#1"]}"##, in: page)
    #expect(approved.confirms(region))
    #expect(!approved.confirms(page.nodes[1]))
    for bad in [
        ##"{"selectable":["#01"]}"##, ##"{"selectable":["#1","#1"]}"##,
        #"{"selectable":[1]}"#, ##"{"selectable":["#1"],"op":"click"}"##, ##"{"selectable":["#3"]}"##,
    ] {
        #expect(throws: DiveError.self) { _ = try AreaReview(bad, in: page) }
    }
}

@Test func aRedrawOrMoveCannotRecycleAnEarlierGraphicClick() throws {
    let (_, page) = try sampleAreas()
    var used = AreaHistory()
    let region = page.nodes[0], bounds = try #require(page.bounds)
    used.record(region, in: bounds)
    #expect(!used.permits(region, in: bounds))
    #expect(used.permits(page.nodes[1], in: bounds))
    var other = page.nodes[1]
    let moved = bounds.offsetBy(dx: 700, dy: 800)
    other.frame = region.frame.offsetBy(dx: 702, dy: 797)
    #expect(!used.permits(other, in: moved))
    let scale = CGAffineTransform(scaleX: 2, y: 2)
    other.frame = region.frame.applying(scale)
    #expect(!used.permits(other, in: bounds.applying(scale)))
    #expect(!used.permits(other, in: nil))
}

private actor AreaReader: AgentModel {
    nonisolated let needsImage = true
    let consensus: Bool
    init(_ consensus: Bool) { self.consensus = consensus }
    var queries = [AgentQuery]()
    func generate(_ query: AgentQuery, fragment: @escaping @MainActor (String) -> Void) async throws -> String {
        queries.append(query)
        switch query.purpose {
        case .plan:
            return ##"{"op":"click","value":"#1","name":"画面区域","expect":"plan-private"}"##
        case .areaReview:
            return consensus ? ##"{"selectable":["#1"]}"## : ##"{"selectable":["#2"]}"##
        default: throw DiveError("Unexpected call")
        }
    }
}

@MainActor @Test func concurrentAreaReaderCannotAuthorizeAnEditOrUseOldEvidence() async throws {
    let (_, page) = try sampleAreas()
    for consensus in [false, true] {
        let model = AreaReader(consensus)
        let run = AgentRun(model: model, overlapReview: true)
        let click = Intent(.click, "#1")
        #expect(throws: DiveError.self) { try run.validate(click, in: page) }
        do {
            let step = try await run.next(goal: "请选中最靠左的图案", scene: page, world: Studio())
            try #require(consensus && step == click)
            try run.validate(step, in: page)
            var changed = page
            changed.image = Data([0])
            #expect(throws: DiveError.self) { try run.validate(step, in: changed) }
            changed = page
            changed.revision = "new"
            #expect(throws: DiveError.self) { try run.validate(step, in: changed) }
            #expect(throws: DiveError.self) { try run.validate(Intent(.click, "#2"), in: page) }
            run.willApply(in: page)
            #expect(throws: DiveError.self) { try run.validate(step, in: page) }
            run.applied(step, target: page.nodes[0], evidence: .verified("new value"))
        } catch let error as DiveError {
            #expect(!consensus && error.localizedDescription.contains("一致"))
            #expect(throws: DiveError.self) { try run.validate(click, in: page) }
        }
        let queries = await model.queries
        #expect(queries.count == 2)
        let reader = try #require(queries.first(where: { $0.purpose == .areaReview }))
        #expect(reader.image == page.image && reader.guide != nil && reader.previous.isEmpty)
        let payload = try #require(try JSONSerialization.jsonObject(with: Data(reader.context.utf8)) as? [String: Any])
        #expect(Set(payload.keys) == ["goal", "imageRegions"])
        #expect(!reader.context.contains("plan-private"))
        run.close("stop")
    }
}
