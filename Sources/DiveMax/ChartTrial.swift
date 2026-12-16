#if DEBUG
import SwiftUI

/// A synthetic chart. Render in a separate process from either client,
/// so both receive just the exact same JPEG and English question.
struct ChartTrial: View {
    private let hours: [Int]
    private let route: String
    private let tint: Color
    init(variant: Int) {
        switch variant {
        case 1:
            hours = [28, 57, 41, 24, 38, 34, 19, 32, 26]
            route = "Harbor"
            tint = Color(hex: 0x10768C)
        case 2:
            hours = [24, 21, 26, 38, 22, 42, 31, 51, 35]
            route = "Willow"
            tint = Color(hex: 0x6562BA)
        default:
            hours = [29, 31, 27, 33, 54, 38, 41, 28, 19]
            route = "Highland"
            tint = Color(hex: 0xB45128)
        }
    }
    private func bar(_ i: Int) -> CGRect {
        let h = hours[i] * 6
        return CGRect(x: 100 + i * 98, y: 510 - h, width: 60, height: h)
    }
    var body: some View {
        let ink = Color(hex: 0x152936)
        let slate = Color(hex: 0x536C7A)
        Canvas { ctx, size in
            ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color(hex: 0xF7F7F2)))
            func caption(
                _ text: String, _ x: CGFloat, _ y: CGFloat, _ font: Font, _ color: Color, _ anchor: UnitPoint = .leading
            ) {
                ctx.draw(Text(text).font(font).foregroundColor(color), at: CGPoint(x: x, y: y), anchor: anchor)
            }
            let small = Font.system(size: 17, weight: .medium, design: .monospaced)
            let mono = Font.system(size: 15, weight: .bold, design: .monospaced)
            caption("CITY RAIL   /   WEEKDAY", 52, 42, mono, tint)
            caption(route + " Station", 50, 86, .system(size: 41, weight: .semibold), ink)
            caption("Boardings per hour", 946, 86, .system(size: 22, weight: .medium), slate, .trailing)
            for tick in stride(from: 0, through: 60, by: 15) {
                let y = CGFloat(510 - tick * 6)
                ctx.fill(
                    Path(CGRect(x: 80, y: y, width: 866, height: tick == 0 ? 2 : 1)),
                    with: .color(slate.opacity(tick == 0 ? 0.8 : 0.3)))
                caption(String(tick), 64, y, small, slate, .trailing)
            }
            for i in hours.indices {
                let box = bar(i)
                ctx.fill(Path(roundedRect: box, cornerRadius: 4), with: .color(tint))
                caption(String(format: "%02d:00", i + 7), box.midX, 541, small, ink, .center)
            }
        }.frame(width: 1000, height: 600)
    }

    @MainActor func write(to url: URL) throws {
        let renderer = ImageRenderer(content: self)
        renderer.scale = 1
        guard let cg = renderer.cgImage, cg.width == 1000, cg.height == 600,
            let data = NSBitmapImageRep(cgImage: cg).representation(
                using: .jpeg, properties: [.compressionFactor: 0.84]),
            let index = hours.indices.max(by: { hours[$0] < hours[$1] })
        else { throw DiveError("无法生成图表") }
        try data.write(to: url, options: .atomic)
        let box = bar(index)
        print(
            try HTTPPlanner.json([
                "x": Int(box.minX), "y": Int(box.minY * 1000 / 600),
                "w": Int(box.width), "h": Int(box.height * 1000 / 600),
            ]))
    }
}
#endif
