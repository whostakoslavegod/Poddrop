import SwiftUI

private extension PlayerLook.Finish {
    var tint: Color {
        switch self {
        case .silver: Color(rgb: 0xD6D9E1)
        case .black, .u2: Color(rgb: 0x17181E)
        case .white: Color(rgb: 0xFAFBFF)
        case .graphite: Color(rgb: 0x5E606A)
        case .slate: Color(rgb: 0x363A46)
        case .spacegray: Color(rgb: 0x838794)
        case .stainless: Color(rgb: 0xABACB1)
        case .blue: Color(rgb: 0x32ABE6)
        case .green: Color(rgb: 0x92CE49)
        case .purple: Color(rgb: 0x8B6DDC)
        case .orange: Color(rgb: 0xFF8A29)
        case .pink: Color(rgb: 0xF059A5)
        case .red: Color(rgb: 0xD52039)
        case .gold: Color(rgb: 0xE2BC83)
        case .yellow: Color(rgb: 0xF5CD29)
        }
    }
}

struct DeviceArt: View {
    let look: PlayerLook

    var body: some View {
        Canvas { context, size in
            let bounds = outline
            let scale = min(size.width / bounds.width, size.height / bounds.height)
            context.translateBy(x: (size.width - bounds.width * scale) / 2, y: (size.height - bounds.height * scale) / 2)
            context.scaleBy(x: scale, y: scale)
            draw(in: &context, bounds: bounds)
        }.accessibilityHidden(true)
    }

    private var outline: CGRect {
        let dimensions: (CGFloat, CGFloat)
        switch look.body {
        case .original, .original3, .original4, .photo: dimensions = (306, 500)
        case .video, .classic: dimensions = (300, 500)
        case .mini: dimensions = (279, 500)
        case .nano1, .nano2, .nano4, .nano5: dimensions = (221, 500)
        case .nano3: dimensions = (377, 500)
        case .nano6: dimensions = (320, 306)
        case .nano7: dimensions = (262, 500)
        case .shuffle1: dimensions = (123, 500)
        case .shuffle2: dimensions = (350, 236)
        case .shuffle3: dimensions = (166, 450)
        case .shuffle4: dimensions = (292, 276)
        case .touch: dimensions = (247, 500)
        case .unknown: dimensions = (275, 355)
        }
        return CGRect(x: 0, y: 0, width: dimensions.0, height: dimensions.1)
    }

    private func draw(in c: inout GraphicsContext, bounds b: CGRect) {
        let style = look.body
        let whiteFace = [.original, .original3, .original4, .photo, .video, .nano1, .shuffle1].contains(style)
        let tint = look.finish ?? (whiteFace ? .white : .silver)
        let dark = [.black, .slate, .spacegray, .graphite].contains(tint)
        let curved = [.mini, .nano2, .nano4, .nano5, .shuffle2, .shuffle3].contains(style)
        let radius: CGFloat = curved ? 9 : style == .classic ? 35 : 25
        PlayerPaint.shell(&c, bounds: b, radius: radius, tint: tint.tint, curved: curved)
        if style == .video || style == .nano1 {
            let shine = Path(roundedRect: b.insetBy(dx: 4, dy: 4), cornerRadius: radius - 4)
            c.fill(shine, with: .linearGradient(Gradient(stops: [
                .init(color: .white.opacity(0.35), location: 0),
                .init(color: .white.opacity(0.10), location: 0.48),
                .init(color: .clear, location: 0.49), .init(color: .clear, location: 1)
            ]), startPoint: .zero, endPoint: CGPoint(x: b.width * 0.75, y: b.height)))
        }

        func controls(_ y: CGFloat, _ diameter: CGFloat, shuffle: Bool = false) {
            let wheelDark = (dark && !shuffle) || style == .shuffle4
            let center: Color = style == .shuffle4 ? Color(white: 0.13) : tint.tint
            PlayerPaint.wheel(c, at: CGPoint(x: b.midX, y: y), diameter: diameter,
                              dark: wheelDark, red: tint == .u2, centerColor: center, shuffle: shuffle)
        }

        func screen(_ y: CGFloat, _ width: CGFloat, _ height: CGFloat, mono: Bool = false) {
            let box = CGRect(x: b.midX - width / 2, y: y, width: width, height: height)
            PlayerPaint.display(&c, in: box, monochrome: mono)
        }

        switch style {
        case .classic, .video:
            screen(27, 258, 195)
            controls(357, 212)
        case .mini:
            screen(51, 197, 149, mono: true)
            controls(343, 201)
        case .nano1, .nano2:
            screen(47, 181, 139)
            controls(339, 167)
        case .nano3:
            screen(26, 310, 232)
            controls(372, 184)
        case .nano4:
            screen(34, 178, 260)
            controls(391, 155)
        case .nano5:
            screen(24, 178, 301)
            controls(406, 136)
        case .nano6:
            c.fill(Path(roundedRect: b.insetBy(dx: 15, dy: 14), cornerRadius: 16), with: .color(Color(white: 0.05)))
            screen(33, 240, 240)
        case .nano7, .touch:
            let touch = style == .touch
            let panel = Path(roundedRect: b.insetBy(dx: 8, dy: 9), cornerRadius: 19, style: .continuous)
            let black = touch || dark
            c.fill(panel, with: .color(black ? Color(white: 0.07) : .white))
            screen(touch ? 53 : 39, b.width - 39, touch ? 379 : 377)
            let button = Path(ellipseIn: CGRect(x: b.midX - 25, y: 430, width: 50, height: 50))
            c.fill(button, with: .linearGradient(Gradient(colors: black ? [.black, Color(white: 0.25)] :
                [Color(white: 0.86), .white]), startPoint: CGPoint(x: b.midX, y: 430), endPoint: CGPoint(x: b.midX, y: 480)))
            c.stroke(button, with: .color(.gray.opacity(0.45)), lineWidth: 1.4)
            let inset = CGRect(x: b.midX - 10, y: 445, width: 20, height: 20)
            c.stroke(touch ? Path(roundedRect: inset, cornerRadius: 4) : Path(ellipseIn: inset),
                     with: .color(black ? .white : tint.tint), lineWidth: 3)
            if touch {
                c.fill(Path(ellipseIn: CGRect(x: b.midX - 5, y: 22, width: 10, height: 10)), with: .color(Color(rgb: 0x444B63)))
            }
        case .shuffle1:
            controls(89, 99, shuffle: true)
            c.fill(Path(CGRect(x: 2, y: 386, width: b.width - 4, height: 3)), with: .color(.black.opacity(0.3)))
        case .shuffle2, .shuffle4:
            controls(b.midY, b.height * 0.82, shuffle: true)
        case .shuffle3:
            c.fill(Path(roundedRect: CGRect(x: 10, y: 5, width: b.width - 20, height: 9), cornerRadius: 4),
                   with: .color(.black.opacity(0.6)))
        case .original, .original3, .original4, .photo:
            screen(39, 221, 170, mono: style != .photo)
            if style == .original3 {
                for i in 0..<4 {
                    let x = 56 + CGFloat(i) * 65
                    c.fill(Path(ellipseIn: CGRect(x: x - 21, y: 231, width: 42, height: 42)), with: .color(.black.opacity(0.09)))
                    let glyph = ["◀◀", "MENU", "▶Ⅱ", "▶▶"][i]
                    c.draw(Text(verbatim: glyph).font(.system(size: 10, weight: .bold)).foregroundColor(.orange),
                           at: CGPoint(x: x, y: 252))
                }
                for diameter: CGFloat in [181, 72] {
                    let circle = Path(ellipseIn: CGRect(x: b.midX - diameter / 2, y: 382 - diameter / 2, width: diameter, height: diameter))
                    c.fill(circle, with: .color(Color(white: diameter == 72 ? 0.98 : 0.9)))
                    c.stroke(circle, with: .color(.gray.opacity(0.6)), lineWidth: 2)
                }
            } else {
                controls(354, style == .original ? 242 : 217)
            }
        case .unknown:
            // A neutral music drive when the device supplies no usable identification.
            PlayerPaint.display(&c, in: b.insetBy(dx: 17, dy: 19))
        }
    }
}

struct DeviceBadge: View {
    @Binding var player: PlayerAppearance
    @State private var expanded = false

    var body: some View {
        let look = player.look
        let label = [look.title, look.detail, look.finish?.name].compactMap { $0 }.joined(separator: " · ")
        Button { expanded.toggle() } label: {
            DeviceArt(look: look).frame(width: 39, height: 52)
                .shadow(color: .black.opacity(0.14), radius: 2, y: 2)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(tr("\(label) · Показать крупнее", "\(label) · Show Larger Image"))
        .accessibilityLabel(label)
        .accessibilityHint(tr("Показать плеер крупнее", "Show a larger image of this iPod"))
        .popover(isPresented: $expanded, arrowEdge: .trailing) {
            VStack(spacing: 8) {
                DeviceArt(look: look).frame(width: 140, height: 163)
                    .shadow(color: .black.opacity(0.18), radius: 5, y: 5).padding(.bottom, 7)
                Text(look.title).font(.title3.bold())
                if let detail = look.detail { Text(detail).foregroundStyle(.secondary) }
                if let colors = PlayerLook.finishes[look.body], colors.count > 1 {
                    Text(tr("Цвет корпуса", "Case Color")).font(.callout).foregroundStyle(.secondary).padding(.top, 4)
                    Picker(tr("Цвет корпуса", "Case Color"), selection: Binding(get: { player.override }, set: { player.setColor($0) })) {
                        Text(player.automatic.finish.map { tr("Авто · \($0.name)", "Automatic · \($0.name)") } ?? tr("Авто", "Automatic"))
                            .tag(PlayerLook.Finish?.none)
                        Divider()
                        ForEach(colors, id: \.self) { color in
                            Text(color.name).tag(Optional(color))
                        }
                    }.labelsHidden()
                    Text(player.preferenceKey == nil ? tr("До закрытия медиатеки", "Until you close this library") : tr("Для этого iPod на этом Mac", "Saved for this iPod on this Mac"))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }.frame(width: 182).padding(20)
        }
    }
}
