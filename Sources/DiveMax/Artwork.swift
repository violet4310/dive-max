import SwiftUI

extension Color {
    init(hex: Int) {
        self.init(
            .sRGB, red: Double(hex >> 16 & 255) / 255, green: Double(hex >> 8 & 255) / 255,
            blue: Double(hex & 255) / 255, opacity: 1)
    }
    static let mintLight = Color(hex: 0x7CF0D6)
    static let soft = Color(hex: 0xA3B1C4)
    static let night = Color(hex: 0x10151F)
    static let card = Color(hex: 0x171E2A)
    static let ink = Color(hex: 0x0B2726)
    static let line = Color.white.opacity(0.10)
}

struct DiveGlyph: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        func at(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: x * rect.width + rect.minX, y: y * rect.height + rect.minY)
        }
        p.move(to: at(0.07, 0.16))
        p.addCurve(to: at(0.5, 0.56), control1: at(0.18, 0.16), control2: at(0.44, 0.33))
        p.addCurve(to: at(0.93, 0.16), control1: at(0.57, 0.33), control2: at(0.82, 0.16))
        p.addQuadCurve(to: at(0.5, 0.94), control: at(0.68, 0.53))
        p.addQuadCurve(to: at(0.07, 0.16), control: at(0.30, 0.49))
        p.closeSubpath()
        p.addEllipse(
            in: CGRect(
                x: rect.midX - rect.width * 0.091, y: rect.minY + rect.height * 0.075,
                width: rect.width * 0.182, height: rect.height * 0.182))
        return p
    }
}

struct PosterArtwork: View {
    let poster: Poster

    var palette: [Color] {
        let codes: [Int]
        switch poster.place {
        case .peaks: codes = [0x101944, 0x386A96, 0xEFADA0, 0xFFC7A6, 0x5D7494, 0x334873, 0x182A51, 0x0A162E]
        case .sea: codes = [0x032F54, 0x0386AB, 0x8FE4D2, 0xFBD5A2, 0x3F9B9B, 0x146C81, 0x064F68, 0x032839]
        case .dune: codes = [0x542840, 0xC05E50, 0xFCAD73, 0xFFD69E, 0xE28A57, 0xB54A36, 0x702F35, 0x311A2F]
        }
        return codes.map(Color.init(hex:))
    }

    var body: some View {
        GeometryReader { g in
            let w = g.size.width, h = g.size.height
            let colors = palette
            ZStack(alignment: .topLeading) {
                Canvas { ctx, size in
                    let rect = CGRect(origin: .zero, size: size)
                    let end = CGPoint(x: w * 0.1, y: h * 0.72)
                    ctx.fill(
                        Path(rect),
                        with: .linearGradient(
                            Gradient(colors: Array(colors.prefix(4))), startPoint: .zero, endPoint: end))
                    let sun = CGPoint(x: 0.757 * w, y: h * 0.335)
                    let r = min(h * 0.125, w * 0.10)
                    if poster.stars {
                        for n in 1...125 {
                            let t = CGFloat(n)
                            let x = (sin(t * 14.91) * 143.253).truncatingRemainder(dividingBy: 1).magnitude * w
                            let y = (cos(t * 11.163) * 55.724).truncatingRemainder(dividingBy: 1).magnitude * h * 0.45
                            let side = CGFloat((n % 5 == 0 ? 1.7 : 0.95)) * w / 600
                            let a = Double(1 - y / h * 2) * (n % 2 == 0 ? 0.65 : 0.9)
                            ctx.fill(
                                Path(ellipseIn: CGRect(x: x, y: y, width: side, height: side)),
                                with: .color(.white.opacity(a)))
                        }
                    }
                    if poster.moon {
                        ctx.fill(
                            Path(rect),
                            with: .radialGradient(
                                Gradient(colors: [Color(hex: 0xFFE4B3).opacity(0.6), .clear]), center: sun,
                                startRadius: r * 0.1, endRadius: r * 3.8))
                        ctx.fill(
                            Path(ellipseIn: CGRect(x: sun.x - r, y: sun.y - r, width: 2 * r, height: 2 * r)),
                            with: .linearGradient(
                                Gradient(colors: [.white, Color(hex: 0xFFE6BC)]),
                                startPoint: CGPoint(x: sun.x, y: sun.y - r), endPoint: CGPoint(x: sun.x, y: sun.y + r)))
                    }
                    for level in 0..<4 {
                        Self.layer(
                            &ctx, size: size, colors: colors, layer: level, place: poster.place, moon: poster.moon)
                    }
                    if poster.grid {
                        for tick in [1.0 / 3, 2.0 / 3] {
                            var grid = Path()
                            grid.move(to: CGPoint(x: w * tick, y: 0))
                            grid.addLine(to: CGPoint(x: w * tick, y: h))
                            grid.move(to: CGPoint(x: 0, y: h * tick))
                            grid.addLine(to: CGPoint(x: w, y: h * tick))
                            ctx.stroke(grid, with: .color(.white.opacity(0.52)), lineWidth: 0.7)
                        }
                    }
                }
                VStack(alignment: .leading, spacing: h * 0.036) {
                    HStack(spacing: 7) {
                        Rectangle().fill(Color.white.opacity(0.88)).frame(width: w * 0.048, height: 1.5)
                        Text(
                            ["ALPINE", "TIDAL", "DUNES"][Poster.Place.allCases.firstIndex(of: poster.place) ?? 0]
                                + "    /    01"
                        )
                        .font(.system(size: w * 0.016, weight: .semibold, design: .monospaced)).tracking(w * 0.003)
                    }
                    Text(poster.title)
                        .font(.system(size: min(w * 0.080, h * 0.148), weight: .semibold, design: .serif))
                        .tracking(w * 0.004).lineLimit(2).minimumScaleFactor(0.35)
                        .frame(width: w * 0.535, alignment: .leading)
                        .shadow(color: .black.opacity(0.17), radius: 10, y: 2)
                }
                .padding(.leading, w * 0.062).padding(.top, h * 0.16).foregroundStyle(.white)
                HStack(spacing: w * 0.013) {
                    DiveGlyph().fill(.white).frame(width: w * 0.031, height: w * 0.031)
                    Text("DIVE  STUDIO").font(.system(size: w * 0.015, weight: .semibold, design: .rounded)).tracking(
                        w * 0.003)
                    Spacer()
                    Text("01    —    03").font(.system(size: w * 0.015, design: .monospaced))
                }
                .foregroundStyle(.white.opacity(0.87)).padding(.horizontal, w * 0.058)
                .padding(.bottom, h * 0.081).frame(maxHeight: .infinity, alignment: .bottom)
            }.clipped()
        }
    }

    static func layer(
        _ ctx: inout GraphicsContext, size: CGSize, colors: [Color], layer: Int,
        place: Poster.Place, moon: Bool
    ) {
        let w = size.width, h = size.height
        let n = CGFloat(layer)
        let ridges: [[CGFloat]] = [
            [0.55, 0.49, 0.54, 0.51, 0.57, 0.52, 0.42, 0.46, 0.35, 0.50, 0.56, 0.51, 0.55, 0.48, 0.44, 0.56, 0.50],
            [0.52, 0.60, 0.58, 0.67, 0.65, 0.56, 0.60, 0.54, 0.50, 0.54, 0.63, 0.58, 0.45, 0.49, 0.40, 0.49, 0.47],
            [0.61, 0.65, 0.70, 0.73, 0.68, 0.74, 0.68, 0.72, 0.66, 0.60, 0.68, 0.71, 0.64, 0.60, 0.64, 0.55, 0.53],
            [0.66, 0.72, 0.71, 0.78, 0.81, 0.81, 0.85, 0.80, 0.84, 0.80, 0.77, 0.74, 0.74, 0.71, 0.64, 0.66, 0.58],
        ]
        var ridge = Path()
        ridge.move(to: CGPoint(x: 0, y: h))
        for i in 0...440 {
            let t = CGFloat(i) / 440
            let y: CGFloat
            switch place {
            case .peaks:
                let k = min(15, Int(t * 16)), f = t * 16 - CGFloat(k)
                let a = ridges[layer][k] * (1 - f) + ridges[layer][k + 1] * f
                let noise = 0.011 * sin(97 * t + 5 * n) + 0.007 * cos(166 * t + 2 * n) + 0.006 * sin(550 * t + n)
                y = a + noise
            case .dune:
                let wave = 0.095 * sin(4.8 * t + 2 * n) + 0.028 * cos(9.6 * t + 3 * n)
                y = 0.53 + n * 0.105 + wave
            case .sea:
                if layer == 0 {
                    y = 0.555
                } else if layer == 1 {
                    y = 0.62 + 0.07 * sin(6 * t) + 0.018 * cos(14 * t)
                } else {
                    y = 0.68 + 0.070 * n + (n == 2 ? -1 : 1) * 0.11 * sin(4 * t + 2 * n) + 0.014 * cos(70 * t)
                }
            }
            ridge.addLine(to: CGPoint(x: t * w, y: y * h))
        }
        ridge.addLine(to: CGPoint(x: w, y: h))
        ridge.closeSubpath()
        let start = CGPoint(x: w * 0.4, y: h * (0.30 + n * 0.128))
        ctx.fill(
            ridge,
            with: .linearGradient(
                Gradient(colors: [colors[4 + layer], colors[min(7, layer + 5)]]), startPoint: start,
                endPoint: CGPoint(x: w * 0.45, y: h)))
        if place == .peaks && layer <= 1 {
            var snow = Path()
            let x = layer == 0 ? 0.50 : 0.875, y = layer == 0 ? 0.35 : 0.40
            snow.move(to: CGPoint(x: x * w, y: (y - 0.032) * h))
            for (dx, dy) in [
                (-0.044, 0.109), (-0.013, 0.060), (-0.009, 0.12), (0.005, 0.063), (0.017, 0.065), (0.049, 0.134),
            ] {
                snow.addLine(to: CGPoint(x: (x + dx) * w, y: (y + dy) * h))
            }
            snow.closeSubpath()
            var clipped = ctx
            clipped.clip(to: ridge)
            clipped.fill(snow, with: .color(Color(hex: 0xFFF3EF).opacity(0.60)))
        }
        if place == .sea && layer < 2 {
            for j in 0..<140 {
                let v = CGFloat(j)
                let x = 0.757 + sin(v * 206.4) * (0.03 + v * 0.0008)
                let y = 0.558 + v * 0.0015
                let strip = CGRect(
                    x: w * x, y: h * y, width: w * (0.006 + 0.024 * abs(sin(v * 3.42))), height: h * 0.004)
                ctx.fill(Path(roundedRect: strip, cornerRadius: 1), with: .color(.white.opacity(moon ? 0.28 : 0.06)))
            }
        }
    }
}
