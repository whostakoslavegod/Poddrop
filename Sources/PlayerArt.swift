import SwiftUI

/// Shared drawing primitives. Coordinates for screens and controls are independent of case size.
enum PlayerPaint {
    static func shell(_ c: inout GraphicsContext, bounds: CGRect, radius: CGFloat, tint: Color, curved: Bool) {
        let rim = Path(roundedRect: bounds, cornerRadius: radius, style: .continuous)
        c.fill(rim, with: .linearGradient(Gradient(colors: [
            metal(0.69), .white, metal(0.53), metal(0.84), metal(0.47), metal(0.36)
        ]), startPoint: .zero, endPoint: CGPoint(x: bounds.width * 0.35, y: bounds.height)))
        c.stroke(rim, with: .color(metal(0.25).opacity(0.55)), lineWidth: 1.2)
        let face = Path(roundedRect: bounds.insetBy(dx: 2.5, dy: 3), cornerRadius: radius - 2, style: .continuous)
        c.fill(face, with: .color(tint))
        c.fill(face, with: .linearGradient(Gradient(stops: [
            .init(color: .black.opacity(0.32), location: 0),
            .init(color: .white.opacity(0.08), location: curved ? 0.06 : 0.025),
            .init(color: .white.opacity(curved ? 0.46 : 0.23), location: curved ? 0.18 : 0.10),
            .init(color: .white.opacity(0.05), location: 0.46),
            .init(color: .black.opacity(curved ? 0.15 : 0.04), location: 0.81),
            .init(color: .white.opacity(0.1), location: curved ? 0.92 : 0.97),
            .init(color: .black.opacity(0.27), location: 1)
        ]), startPoint: .zero, endPoint: CGPoint(x: bounds.width, y: 0)))
        c.fill(face, with: .linearGradient(Gradient(colors: [
            .white.opacity(0.36), .white.opacity(0.07), .clear, .black.opacity(0.05), .black.opacity(0.13)
        ]), startPoint: .zero, endPoint: CGPoint(x: 0, y: bounds.height)))
        c.stroke(face, with: .color(.white.opacity(0.46)), lineWidth: 1.3)
    }

    static func display(_ c: inout GraphicsContext, in box: CGRect, monochrome: Bool = false) {
        let top = CGPoint(x: box.midX, y: box.minY), bottom = CGPoint(x: box.midX, y: box.maxY)
        let bezel = Path(roundedRect: box, cornerRadius: 8)
        c.stroke(bezel, with: .linearGradient(Gradient(colors: [metal(0.37), .white.opacity(0.75)]),
                                            startPoint: top, endPoint: bottom), lineWidth: 4)
        c.fill(bezel, with: .color(monochrome ? metal(0.4) : Color(white: 0.06)))
        let glass = Path(roundedRect: box.insetBy(dx: 4, dy: 4), cornerRadius: 5)
        let colors = monochrome ? [Color(red: 0.67, green: 0.74, blue: 0.72), Color(red: 0.86, green: 0.9, blue: 0.84)] :
            [Color(red: 0.17, green: 0.21, blue: 0.28), Color(red: 0.04, green: 0.07, blue: 0.12), Color(red: 0.07, green: 0.12, blue: 0.2)]
        c.fill(glass, with: .linearGradient(Gradient(colors: colors), startPoint: box.origin, endPoint: bottom))
        if !monochrome {
            c.fill(glass, with: .radialGradient(Gradient(colors: [Color.blue.opacity(0.36), .clear]),
                   center: CGPoint(x: box.midX, y: box.midY), startRadius: 0, endRadius: box.width * 0.56))
        }
        let height = min(box.height * 0.6, box.width * 0.53)
        let wave = box.insetBy(dx: box.width * 0.09, dy: (box.height - height) / 2)
        PlayerWave.paint(&c, in: wave, compact: box.width < 190, monochrome: monochrome)
        c.stroke(glass, with: .color(.white.opacity(0.16)), lineWidth: 1)
    }

    static func wheel(_ context: GraphicsContext, at point: CGPoint, diameter: CGFloat,
                      dark: Bool, red: Bool, centerColor: Color? = nil, shuffle: Bool = false) {
        var c = context
        let scale = diameter / 212
        c.translateBy(x: point.x - 150 * scale, y: point.y - 357 * scale)
        c.scaleBy(x: scale, y: scale)
        let wheel = Path(ellipseIn: CGRect(x: 44, y: 251, width: 212, height: 212))
        let center = Path(ellipseIn: shuffle ? CGRect(x: 96, y: 303, width: 108, height: 108) : CGRect(x: 110, y: 317, width: 80, height: 80))
        let upper = CGPoint(x: 150, y: 251), lower = CGPoint(x: 150, y: 463)
        c.stroke(wheel, with: .linearGradient(Gradient(colors: [metal(0.42), metal(0.63), .white]),
                                            startPoint: upper, endPoint: lower), lineWidth: 4)
        let ring: [Color] = red ? [.red, Color(red: 0.75, green: 0.01, blue: 0.08)] :
            dark ? [metal(0.22), metal(0.09), metal(0.15)] : [metal(0.93), .white, metal(0.95)]
        c.fill(wheel, with: .linearGradient(Gradient(colors: ring),
                                           startPoint: upper, endPoint: lower))
        c.stroke(center, with: .linearGradient(Gradient(colors: [metal(0.46), metal(0.74), .white]),
                                             startPoint: CGPoint(x: 150, y: 317),
                                             endPoint: CGPoint(x: 150, y: 397)), lineWidth: 4)
        c.fill(center, with: .linearGradient(Gradient(colors: [metal(0.92), metal(0.77), metal(0.85)]),
                                           startPoint: CGPoint(x: 123, y: 325),
                                           endPoint: CGPoint(x: 169, y: 397)))
        if let centerColor {
            c.fill(center, with: .color(centerColor))
            c.fill(center, with: .linearGradient(Gradient(colors: [.white.opacity(0.24), .black.opacity(0.12)]),
                   startPoint: CGPoint(x: 130, y: 317), endPoint: CGPoint(x: 165, y: 397)))
        }
        c.stroke(center, with: .color(metal(0.5).opacity(0.6)), lineWidth: 1.2)

        let ink = (red || dark) ? Color.white.opacity(0.83) : metal(0.44)
        if shuffle {
            let font = Font.system(size: 32, weight: .semibold)
            c.draw(Text(verbatim: "+").font(font).foregroundColor(ink), at: CGPoint(x: 150, y: 275))
            c.draw(Text(verbatim: "−").font(font).foregroundColor(ink), at: CGPoint(x: 150, y: 436))
        } else {
            c.draw(Text(verbatim: "MENU").font(.system(size: 13, weight: .bold)).foregroundColor(ink), at: CGPoint(x: 150, y: 283))
        }
        var symbols = Path()
        func triangle(x: CGFloat, y: CGFloat, width: CGFloat) {
            symbols.move(to: CGPoint(x: x, y: y - 6))
            symbols.addLine(to: CGPoint(x: x + width, y: y))
            symbols.addLine(to: CGPoint(x: x, y: y + 6))
            symbols.closeSubpath()
        }
        for d: CGFloat in [-1, 1] {
            triangle(x: 150 + d * 63, y: 357, width: 9 * d)
            triangle(x: 150 + d * 72, y: 357, width: 9 * d)
            symbols.addRect(CGRect(x: 149 + d * 82, y: 351, width: 2.5, height: 12))
        }
        let y: CGFloat = shuffle ? 357 : 431
        triangle(x: 139, y: y, width: 10)
        symbols.addRect(CGRect(x: 151, y: y - 6, width: 3.5, height: 12))
        symbols.addRect(CGRect(x: 157, y: y - 6, width: 3.5, height: 12))
        c.fill(symbols, with: .color(ink))
    }

    private static func metal(_ value: Double) -> Color {
        Color(red: value * 0.986, green: value * 0.995, blue: min(value * 1.02, 1))
    }
}

/// The same waveform, simplified at app-icon scale.
enum PlayerWave {
    static func paint(_ context: inout GraphicsContext, in box: CGRect, compact: Bool = false, monochrome: Bool = false) {
        let pattern: [CGFloat] = compact
            ? [0.23, 0.6, 1, 0.46, 0.78, 0.42, 0.20]
            : [0.06, 0.14, 0.25, 0.16, 0.37, 0.66, 0.48, 0.29, 0.53, 0.78, 1, 0.73, 0.45,
               0.28, 0.49, 0.64, 0.37, 0.59, 0.83, 0.61, 0.36, 0.19, 0.33, 0.45, 0.20, 0.13, 0.06]
        let step = box.width / CGFloat(pattern.count)
        let width = step * (compact ? 0.63 : 0.65)
        var bars = Path()
        for (index, fraction) in pattern.enumerated() {
            let x = box.minX + step * (CGFloat(index) + 0.5)
            let h = max(width, box.height * fraction)
            bars.addRoundedRect(in: CGRect(x: x - width / 2, y: box.midY - h / 2, width: width, height: h),
                                cornerSize: CGSize(width: width / 2, height: width / 2))
        }
        if monochrome {
            context.fill(bars, with: .color(Color(white: 0.2)))
            return
        }
        let colors = [
            Color(red: 0.24, green: 0.47, blue: 1),
            Color(red: 0.08, green: 0.76, blue: 1),
            Color(red: 0.51, green: 1, blue: 0.87)
        ]
        context.fill(bars, with: .linearGradient(Gradient(colors: colors),
            startPoint: CGPoint(x: box.minX, y: box.midY), endPoint: CGPoint(x: box.maxX, y: box.midY)))
    }
}

