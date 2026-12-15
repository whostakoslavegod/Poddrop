import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import MinpodKit

/// Offline display fixture. The only files it creates are the native artwork files.
enum SampleAlbums {
    static func make(at root: URL) throws -> Library {
        let device = IPodDevice(mountPoint: root, volumeName: "iPod", firewireGUID: nil,
                                modelNumber: "MC293", serialNumber: nil, family: .classic7)
        let directory = device.controlDir.appendingPathComponent("Artwork")
        guard !FileManager.default.fileExists(atPath: device.controlDir.path) else { throw PodError.file }

        let catalog: [(String, [(String, Int)])] = [
            ("Brian Eno", [("Ambient 1: Music for Airports", 4), ("Another Green World", 14),
                           ("Apollo: Atmospheres & Soundtracks", 12), ("Before and After Science", 10),
                           ("Discreet Music", 4), ("Here Come the Warm Jets", 10), ("Thursday Afternoon", 1)]),
            ("Air", [("Moon Safari", 10), ("Talkie Walkie", 10), ("Pocket Symphony", 12)]),
            ("Björk", [("Debut", 11), ("Post", 11), ("Homogenic", 10), ("Vespertine", 12)]),
            ("Duke Ellington & John Coltrane", [("Duke Ellington & John Coltrane", 7)]),
            ("Grouper", [("Dragging a Dead Deer Up a Hill", 12), ("Ruins", 8)]),
            ("Isaac Hayes", [("Hot Buttered Soul", 4), ("Shaft", 15)]),
            ("John Coltrane Quartet", [("Ballads", 8), ("Crescent", 5)]),
            ("Lauryn Hill", [("The Miseducation of Lauryn Hill", 16)]),
            ("Miles Davis", [("Kind of Blue", 5), ("Sketches of Spain", 5), ("In a Silent Way", 2), ("Bitches Brew", 6)]),
            ("Portishead", [("Dummy", 11), ("Portishead", 11), ("Third", 11)])
        ]
        var songs = [Track](), covers = [UInt64: Data]()
        var design = 0
        for (artist, albums) in catalog {
            for (album, count) in albums {
                let picture = album == "Ruins" ? nil : try poster(design)
                if picture != nil { design += 1 }
                for n in 1...count {
                    let id = songs.count + 1
                    let seconds = count == 1 ? 3660 : 150 + (id * 43) % 310
                    songs.append(Track(id: UInt32(id), dbid: UInt64(id), title: tr("Трек \(n)", "Track \(n)"), artist: artist,
                                       album: album, genre: "", lengthMS: UInt32(seconds * 1000),
                                       sizeBytes: UInt32(seconds * 32_000), trackNumber: UInt32(n), year: 0,
                                       ipodPath: ":iPod_Control:Music:F00:\(id).mp3"))
                    covers[UInt64(id)] = picture
                }
            }
        }

        // ClassicArtwork only needs a track list with persistent IDs for its links.
        func chunk(_ tag: String, _ children: [Chunk] = []) -> Chunk {
            Chunk(magic: tag, header: [UInt8](repeating: 0, count: tag == "mhit" ? 0x164 : 16),
                  children: children, trailing: [], hasTotalLen: tag != "mhlt")
        }
        let tracks = songs.map { song in
            let track = chunk("mhit")
            track.setU64(at: 0x70, song.dbid)
            return track
        }
        let section = chunk("mhsd", [chunk("mhlt", tracks)])
        section.setU32(at: 12, 1)
        let db = ITunesDB(root: chunk("mhbd", [section]), sourceBytes: [])
        let plan = try ClassicArtwork.plan(database: nil, fileSizes: [:], covers: covers, tracks: db)
        guard plan.links.count == covers.count, Set(plan.links.values).count == design else { throw PodError.invalid }
        for i in songs.indices { songs[i].artworkID = plan.links[songs[i].dbid] ?? 0 }
        // This track must pick up the album art even in a filtered single-track list.
        if let i = songs.firstIndex(where: { $0.album.hasPrefix("Apollo") && $0.trackNumber == 2 }) {
            songs[i].artworkID = 0
            songs[i].dbid = 90_000
            songs[i].albumArtist = songs[i].artist
            songs[i].artist += tr(" feat. Гость", " feat. Guest")
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for (file, bytes) in plan.appends {
            try bytes.write(to: directory.appendingPathComponent(file), options: .withoutOverwriting)
        }
        try plan.database.write(to: directory.appendingPathComponent("ArtworkDB"), options: .withoutOverwriting)
        return Library(device: device, fingerprint: UUID().uuidString, songs: songs, folders: [:],
                       readOnly: nil, undo: nil, capacity: 160_000_000_000, free: 48_200_000_000)
    }

    /// Seven poster compositions, printed in different palettes for subsequent albums.
    static func poster(_ design: Int, format: UTType = .png) throws -> Data {
        let inks: [[Int]] = [
            [0x122F43, 0x49849A, 0xBADACD, 0xFFF0CC, 0xEB6547],
            [0x0C3736, 0x347D68, 0x91BDA0, 0xF5E9AE, 0xFC9B64],
            [0x10142B, 0x3A4577, 0x99ADC7, 0xF5E8DC, 0xF68C50],
            [0x1D2249, 0x334DD3, 0x85CCD0, 0xF7EACA, 0xE96048],
            [0x241C43, 0x635491, 0xCC9BB4, 0xFFEABC, 0xFA9967],
            [0x392136, 0xAC3742, 0xFD7750, 0xFFE5AB, 0xD12F28],
            [0x2F374E, 0xB45E52, 0xFFB88C, 0xFFF1D1, 0x439EAA]
        ]
        let palette = inks[(design + 2 * (design / 7)) % inks.count]
        let space = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(data: nil, width: 320, height: 320, bitsPerComponent: 8,
                                  bytesPerRow: 1280, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { throw PodError.file }
        func color(_ i: Int, alpha: CGFloat = 1) -> CGColor {
            let rgb = palette[i]
            return CGColor(red: CGFloat(rgb >> 16) / 255, green: CGFloat(rgb >> 8 & 255) / 255,
                           blue: CGFloat(rgb & 255) / 255, alpha: alpha)
        }
        func box(_ i: Int, _ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) {
            ctx.setFillColor(color(i))
            ctx.fill(CGRect(x: x, y: y, width: w, height: h))
        }
        func disk(_ i: Int, _ x: CGFloat, _ y: CGFloat, _ r: CGFloat) {
            ctx.setFillColor(color(i))
            ctx.fillEllipse(in: CGRect(x: x-r, y: y-r, width: 2*r, height: 2*r))
        }
        func shape(_ i: Int, _ points: [(CGFloat, CGFloat)]) {
            ctx.setFillColor(color(i))
            ctx.addLines(between: points.map { CGPoint(x: $0.0, y: $0.1) })
            ctx.fillPath()
        }
        func fade(_ i: Int, _ j: Int, from y: CGFloat, to end: CGFloat) {
            guard let gradient = CGGradient(colorsSpace: space, colors: [color(i), color(j)] as CFArray,
                                            locations: nil) else { return }
            ctx.drawLinearGradient(gradient, start: CGPoint(x: 0, y: y), end: CGPoint(x: 0, y: end), options: [])
        }
        switch design % 7 {
        case 0: // Cantilevered concrete terraces
            fade(1, 2, from: 320, to: 0)
            disk(4, 222, 220, 58)
            for i in 0..<4 {
                let x = CGFloat(i) * 55 + 90, y = 231 - CGFloat(i) * 68
                box(0, 0, y-60, x, 60)
                shape(1, [(0, y-60), (x, y-60), (x+45, y-93), (0, y-93)])
                box(3, 0, y-16, x+23, 16)
                for j in 0...5 { box(2, x-10-CGFloat(j)*38, y-60, 6, 44) }
            }
        case 1: // Two headlands and a reflection
            fade(2, 3, from: 320, to: 123)
            disk(4, 129, 199, 48)
            shape(2, [(0, 234), (85, 151), (177, 175), (320, 242), (320, 121), (0, 121)])
            shape(1, [(0, 218), (66, 196), (155, 124), (0, 124)])
            fade(3, 1, from: 124, to: 0)
            for i in 0..<16 {
                let width = CGFloat(74 - i*4)
                box(4, 129-width/2 + sin(CGFloat(i)*2)*8, 118-CGFloat(i)*5, width, 3)
            }
            shape(0, [(320, 205), (239, 154), (175, 114), (320, 104)])
            shape(0, [(0, 99), (58, 61), (241, 0), (0, 0)])
        case 2: // A transit
            fade(0, 1, from: 320, to: 0)
            for i in 1...47 { disk(3, CGFloat(i*113%320), CGFloat(i*i*87%319), i%7 == 0 ? 1.8 : 0.8) }
            disk(3, 172, 167, 107)
            disk(0, 146, 146, 99)
            ctx.translateBy(x: 160, y: 160)
            ctx.rotate(by: 0.55)
            ctx.setStrokeColor(color(2))
            ctx.setLineWidth(1.6)
            ctx.strokeEllipse(in: CGRect(x: -191, y: -44, width: 382, height: 88))
            disk(4, -105, -37, 22)
        case 3: // Interlocking arcs
            box(3, 0, 0, 320, 320)
            for i in 0..<8 {
                let r = CGFloat(122-i*14)
                disk(i.isMultiple(of: 2) ? 1 : 3, 160, 164, r)
            }
            box(3, 160, 0, 160, 320)
            disk(4, 227, 233, 66)
            box(0, 160, 42, 133, 122)
            shape(2, [(160, 42), (293, 42), (160, 164)])
        case 4: // Layered ridgelines
            fade(1, 3, from: 320, to: 0)
            disk(3, 224, 214, 39)
            for j in 0..<14 {
                let t = CGFloat(j)
                ctx.setFillColor(color(0, alpha: 0.11 + 0.035*t))
                ctx.move(to: .zero)
                for p in stride(from: 0, through: 320, by: 4) {
                    let x = CGFloat(p)
                    let y = 191 - t*13 + 36*sin(x/54 + t/4) + 9*cos(x/24 - t/5)
                    ctx.addLine(to: CGPoint(x: x, y: y))
                }
                ctx.addLine(to: CGPoint(x: 320, y: 0))
                ctx.fillPath()
            }
        case 5: // Rising sun and converging rays
            fade(4, 2, from: 320, to: 0)
            disk(3, 159, 169, 114)
            for i in -10...10 {
                let x = 160 + CGFloat(i)*34
                shape(0, [(160, 133), (x-10, 0), (x+9, 0)])
            }
            disk(4, 159, 141, 45)
        default: // Arched doorway over a swimming pool
            box(2, 0, 0, 320, 320)
            disk(1, 165, 172, 91)
            box(1, 74, 46, 182, 126)
            disk(0, 165, 158, 69)
            box(0, 96, 46, 138, 112)
            shape(1, [(320, 271), (256, 166), (256, 49), (320, 49)])
            box(3, 0, 47, 320, 24)
            box(4, 0, 0, 320, 47)
            for i in 0..<8 { box(2, 69 + sin(CGFloat(i)*2)*13, CGFloat(i)*6, 164, 3) }
        }
        let bytes = NSMutableData()
        guard let image = ctx.makeImage(),
              let file = CGImageDestinationCreateWithData(bytes, format.identifier as CFString, 1, nil)
        else { throw PodError.file }
        CGImageDestinationAddImage(file, image, nil)
        guard CGImageDestinationFinalize(file) else { throw PodError.file }
        return bytes as Data
    }
}
