import SwiftUI

extension Color {
    init(rgb value: UInt32) {
        self.init(red: Double(value >> 16 & 255) / 255, green: Double(value >> 8 & 255) / 255,
                  blue: Double(value & 255) / 255)
    }
}

struct LibraryIcon: View {
    enum Kind: String, CaseIterable {
        case folder = "folder"
        case artist = "person.2"
        case album = "square.stack"
        case music = "music.note"
        case photo = "photo"
        case copies = "square.on.square"
        case lastFM = "waveform"

        init(_ mode: Mode) {
            switch mode {
            case .folders: self = .folder
            case .artists: self = .artist
            case .albums: self = .album
            case .songs: self = .music
            }
        }
    }

    let kind: Kind
    let selected: Bool

    init(_ kind: Kind, selected: Bool = false) {
        self.kind = kind
        self.selected = selected
    }

    var body: some View {
        Image(systemName: kind.rawValue)
            .symbolVariant(selected ? .fill : .none)
            .symbolRenderingMode(.monochrome)
            .font(.system(size: 16, weight: .medium))
            .foregroundStyle(selected ? Color.accentColor : Color.primary.opacity(0.78))
            .frame(width: 22, height: 22)
            .accessibilityHidden(true)
    }
}

struct MusicThumbnail: View {
    let source: PodThumbnails
    enum Item { case row(BrowserRow), play(UInt64) }
    let item: Item
    let enabled: Bool
    @State private var bitmap: CGImage?

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 5, style: .continuous)
        ZStack {
            if let bitmap {
                Image(decorative: bitmap, scale: 1)
                    .resizable().interpolation(.high).scaledToFill()
            } else {
                shape.fill(Color.primary.opacity(0.055))
                Image(systemName: "music.note").font(.system(size: 17)).foregroundStyle(.secondary)
            }
        }
        .frame(width: 42, height: 42)
        .clipShape(shape)
        .overlay { shape.strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.6) }
        .accessibilityHidden(true)
        .task(id: enabled) {
            guard enabled, bitmap == nil else { return }
            let image: CGImage?
            switch item {
            case .play(let id): image = await source.image(forDBID: id)
            case .row(let row) where row.kind == .track: image = await source.image(for: row.songs[0])
            case .row(let row): image = await source.image(for: row.songs)
            }
            guard !Task.isCancelled else { return }
            bitmap = image
        }
        .onDisappear { bitmap = nil }
    }
}
