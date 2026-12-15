import SwiftUI
import AppKit

/// A translucent wave and the outline of a click wheel on a single blue surface.
private struct PoddropIcon: View {
    let pixels: Int

    private var tile: some View {
        let mask = RoundedRectangle(cornerRadius: 186, style: .continuous)
        return mask
            .fill(LinearGradient(colors: [
                Color(red: 0.12, green: 0.78, blue: 1),
                Color(red: 0.02, green: 0.49, blue: 1),
                Color(red: 0.06, green: 0.24, blue: 0.91)
            ], startPoint: UnitPoint(x: 0.24, y: 0), endPoint: .bottomTrailing))
            .overlay {
                mask.fill(RadialGradient(colors: [.white.opacity(0.28), .clear],
                                         center: .topLeading, startRadius: 0, endRadius: 520))
                mask.strokeBorder(LinearGradient(colors: [.white.opacity(0.64), .white.opacity(0.04),
                                                         .white.opacity(0.24)],
                                                 startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 6)
            }
            .frame(width: 824, height: 824)
            .shadow(color: .black.opacity(0.22), radius: 15, y: 13)
    }

    private var mark: some View {
        let small = pixels <= 32
        let tiny = pixels == 16
        // At Finder list sizes align the bars to full pixels and keep the gaps open.
        let heights: [CGFloat] = tiny ? [152, 306, 204] : [118, 362, 190, 286, 104]
        return ZStack {
            Circle().strokeBorder(LinearGradient(colors: [.white.opacity(0.97), .white.opacity(0.72)],
                                                  startPoint: .top, endPoint: .bottom),
                                  lineWidth: tiny ? 60 : small ? 46 : 36)
                .frame(width: small ? 672 : 648, height: small ? 672 : 648)
            HStack(spacing: small ? (tiny ? 64 : 32) : 33) {
                ForEach(heights.indices, id: \.self) { i in
                    Capsule()
                        .fill(LinearGradient(colors: [.white, .white.opacity(0.88)],
                                             startPoint: .top, endPoint: .bottom))
                        .frame(width: small ? 64 : 60, height: heights[i])
                }
            }
            .offset(x: tiny ? 32 : 0)
        }
        .compositingGroup()
        .shadow(color: Color(red: 0, green: 0.14, blue: 0.58).opacity(0.23), radius: 9, y: 7)
    }

    var body: some View {
        ZStack {
            tile
            mark
        }
        .frame(width: 1024, height: 1024)
    }
}

@main
struct MakeIcon {
    private static func chunk(_ code: String, data: Data) -> Data {
        var result = Data(code.utf8)
        var length = UInt32(data.count + 8).bigEndian
        withUnsafeBytes(of: &length) { result.append(contentsOf: $0) }
        result.append(data)
        return result
    }

    @MainActor static func main() throws {
        // Usage: MakeIcon output.iconset [output.icns]
        guard (2...3).contains(CommandLine.arguments.count) else { throw CocoaError(.fileWriteInvalidFileName) }
        let dir = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var payload = Data()
        let sizes = [(16, "icp4", "ic11"), (32, "icp5", "ic12"), (128, "ic07", "ic13"),
                     (256, "ic08", "ic14"), (512, "ic09", "ic10")]
        for (size, standard, retina) in sizes {
            for factor in [1, 2] {
                let renderer = ImageRenderer(content: PoddropIcon(pixels: size * factor))
                renderer.scale = CGFloat(size * factor) / 1024
                guard let image = renderer.cgImage,
                      let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
                else { throw CocoaError(.fileWriteUnknown) }
                let suffix = factor == 2 ? "@2x" : ""
                try png.write(to: dir.appendingPathComponent("icon_\(size)x\(size)\(suffix).png"))
                payload.append(chunk(factor == 2 ? retina : standard, data: png))
            }
        }
        if CommandLine.arguments.count == 3 {
            let file = URL(fileURLWithPath: CommandLine.arguments[2])
            try chunk("icns", data: payload).write(to: file, options: .atomic)
        }
    }
}
