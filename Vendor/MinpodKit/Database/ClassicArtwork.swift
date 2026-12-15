import Foundation
import CoreGraphics
import ImageIO

/// Thumbnail fields as stored in MHNI. Dimensions describe the visible region,
/// not the row stride. A damaged filename is reported as an empty string.
public struct ClassicThumbnail: Hashable, Sendable {
    public let formatID: UInt32
    public let file: String
    public let offset: Int64
    public let size: Int
    public let width, height, hpad, vpad: Int

    public func moved(to file: String, offset: Int64) -> ClassicThumbnail {
        ClassicThumbnail(formatID: formatID, file: file, offset: offset, size: size,
                         width: width, height: height, hpad: hpad, vpad: vpad)
    }
}

public struct ClassicImage: Hashable, Sendable {
    public let imageID: UInt32
    public let dbid: UInt64
    public let originalSize: UInt32
    public let thumbnails: [ClassicThumbnail]
}

public struct ClassicArtworkPlan: Sendable {
    public let database: Data
    public let appends: [String: Data]
    public let links: [UInt64: UInt32]
}

private enum CoverError: LocalizedError {
    case structure, image, tracks, size

    var errorDescription: String? {
        switch self {
        case .structure: return "Не удалось проверить структуру ArtworkDB. Обложки на iPod не изменены."
        case .image: return "Не удалось прочитать изображение или подготовить миниатюры обложки."
        case .tracks: return "Не удалось однозначно связать обложку с треками в медиатеке."
        case .size: return "Слишком много обложек для одной операции. Выберите меньше альбомов."
        }
    }
}

/// Pure in-memory reader and append planner. The caller owns the transaction
/// across ArtworkDB, iTunesDB and thumbnail files. No device I/O happens here.
public enum ClassicArtwork {
    private struct Format {
        let id: UInt32
        let side: Int
        let stride: Int
        var size: Int { side * stride * 2 }
    }
    private static let formats = [
        Format(id: 1055, side: 128, stride: 128),
        Format(id: 1060, side: 320, stride: 320),
        Format(id: 1061, side: 55, stride: 56)
    ]

    private static func list(_ root: Chunk, _ type: UInt16, _ tag: String) throws -> Chunk {
        let sets = root.children.filter { $0.magic == "mhsd" && $0.u16(at: 12) == type }
        guard sets.count == 1, let section = sets.first, section.children.count == 1,
              let table = section.firstChild(tag), !table.hasTotalLen else { throw CoverError.structure }
        return table
    }

    private static func parse(_ data: Data) throws -> Chunk {
        guard data.starts(with: "mhfd".utf8), let root = try? ChunkParser(data).parse(),
              root.header.count >= 32, root.u32(at: 20) == root.children.count,
              Data(ChunkSerializer().serialize(root)) == data else { throw CoverError.structure }
        return root
    }

    private static func filename(_ object: Chunk, format: UInt32) -> String {
        guard object.u16(at: 12) == 3, object.trailing.count >= 12 else { return "" }
        let payload = object.trailing
        let bytes = Int(le32(payload, 0))
        guard bytes > 0, bytes <= 128, bytes + 12 <= payload.count else { return "" }
        let encoding: String.Encoding = payload[4] == 2 ? .utf16LittleEndian : .utf8
        guard let decoded = String(bytes: payload[12..<(12+bytes)], encoding: encoding) else { return "" }
        let name = decoded.drop(while: { $0 == ":" }).prefix(while: { $0 != "\0" })
        let prefix = "F\(format)_"
        guard name.hasPrefix(prefix), name.hasSuffix(".ithmb") else { return "" }
        let number = name.dropFirst(prefix.count).dropLast(6)
        guard !number.isEmpty, number.utf8.allSatisfy({ (48...57).contains($0) }),
              let index = UInt32(number), index > 0 else { return "" }
        return String(name)
    }

    private static func readImage(_ image: Chunk) throws -> ClassicImage {
        guard image.magic == "mhii", image.header.count >= 52 else { throw CoverError.structure }
        var thumbs = [ClassicThumbnail]()
        for object in image.children where object.magic == "mhod" && object.u16(at: 12) == 2 {
            let bytes = object.trailing
            guard bytes.count >= 36, bytes.starts(with: "mhni".utf8) else { continue }
            let format = le32(bytes, 16)
            let nested = try? ChunkParser(bytes).parse()
            let file = nested?.firstChild("mhod").map { filename($0, format: format) } ?? ""
            func signed(_ o: Int) -> Int {
                Int(Int16(bitPattern: UInt16(bytes[o]) | UInt16(bytes[o+1]) << 8))
            }
            thumbs.append(ClassicThumbnail(formatID: format, file: file, offset: Int64(le32(bytes,20)),
                                           size: Int(le32(bytes,24)), width: signed(34), height: signed(32),
                                           hpad: signed(30), vpad: signed(28)))
        }
        return ClassicImage(imageID: image.u32(at: 16), dbid: image.u64(at: 20),
                            originalSize: image.u32(at: 48), thumbnails: thumbs)
    }

    public static func records(in data: Data) throws -> [ClassicImage] {
        try list(parse(data), 1, "mhli").children.map(readImage)
    }

    /// Relocation preserves image IDs, reference counts, order, padding and
    /// per-image display geometry. Each affected MHNI is an opaque payload
    /// inside an MHOD, so rewrite that subtree separately from its parent.
    public static func relocating(_ database: Data, to replacements: [ClassicThumbnail: ClassicThumbnail]) throws -> Data {
        let root = try parse(database)
        let images = try list(root, 1, "mhli").children
        let original = try images.map(readImage)
        guard !replacements.isEmpty else { return database }
        let serializer = ChunkSerializer()
        var touched = Set<ClassicThumbnail>()
        var expected = [ClassicImage]()
        for (image, info) in zip(images, original) {
            let objects = image.children.filter {
                $0.magic == "mhod" && $0.u16(at: 12) == 2 &&
                $0.trailing.count >= 36 && $0.trailing.starts(with: "mhni".utf8)
            }
            guard objects.count == info.thumbnails.count,
                  objects.count == image.children.filter({ $0.magic == "mhod" && $0.u16(at: 12) == 2 }).count
            else { throw CoverError.structure }
            for (object, old) in zip(objects, info.thumbnails) {
                guard let new = replacements[old] else { continue }
                touched.insert(old)
                guard let format = formats.first(where: { $0.id == old.formatID }),
                      old.size == format.size, !old.file.isEmpty,
                      new == old.moved(to: new.file, offset: new.offset),
                      new.offset >= 0, new.offset <= Int64(UInt32.max) - Int64(format.size),
                      new.offset % Int64(format.size) == 0 else { throw CoverError.structure }
                if old == new { continue }
                let location = try ChunkParser(object.trailing).parse()
                guard location.header.count >= 36, serializer.serialize(location) == object.trailing,
                      let path = location.firstChild("mhod"), path.header.count >= 16,
                      filename(path, format: format.id) == old.file else { throw CoverError.structure }
                location.setU32(at: 20, UInt32(new.offset))
                if old.file != new.file {
                    // Rewrite only the path and its alignment bytes. Keep the
                    // unknown words on either side of the nested header intact.
                    let prefix = "F\(format.id)_"
                    let digits = new.file.dropFirst(prefix.count).dropLast(6)
                    let length = Int(le32(path.trailing, 0))
                    guard let number = UInt32(digits), number > 0,
                          new.file == "\(prefix)\(number).ithmb",
                          path.trailing.count == 12 + length + Int(path.u8(at: 15)) else { throw CoverError.structure }
                    let name = (":" + new.file).utf16
                    let body = ByteWriter()
                    body.appendUInt32(UInt32(name.count * 2))
                    body.appendUInt8(2)
                    body.append(Array(path.trailing[5..<12]))
                    for unit in name { body.appendUInt16(unit) }
                    let pad = (4 - (body.count % 4)) % 4
                    body.appendZeros(pad)
                    path.setU8(at: 15, UInt8(pad))
                    path.trailing = body.bytes
                }
                object.trailing = serializer.serialize(location)
            }
            expected.append(ClassicImage(imageID: info.imageID, dbid: info.dbid, originalSize: info.originalSize,
                                         thumbnails: info.thumbnails.map { replacements[$0] ?? $0 }))
        }
        let result = Data(serializer.serialize(root))
        guard touched.count == replacements.count, try records(in: result) == expected else { throw CoverError.structure }
        return result
    }

    public static func link(imageID: UInt32, originalSize: UInt32, to mhit: Chunk) throws {
        guard imageID > 0, mhit.magic == "mhit", mhit.header.count >= 0x164 else { throw CoverError.tracks }
        mhit.setU16(at: 0x7C, 1)
        mhit.setU16(at: 0x7E, 0xffff)
        mhit.setU32(at: 0x80, originalSize)
        mhit.setU8(at: 0xa4, 1)
        mhit.setU32(at: 0x160, imageID)
    }

    private static func decode(_ data: Data) -> CGImage? {
        guard data.count <= 64 * 1024 * 1024, let src = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetCount(src) > 0,
              CGImageSourceGetStatusAtIndex(src, 0) == .statusComplete else { return nil }
        // Decode close to the largest display size instead of expanding a full scan.
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                       kCGImageSourceCreateThumbnailWithTransform: true,
                                       kCGImageSourceThumbnailMaxPixelSize: 640,
                                       kCGImageSourceShouldCacheImmediately: true]
        return CGImageSourceCreateThumbnailAtIndex(src, 0, options as CFDictionary)
    }

    public static func canDecode(_ data: Data) -> Bool { decode(data) != nil }

    private static func bitmap(_ image: CGImage, _ format: Format) throws -> Data {
        let n = format.side
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: n, height: n, bitsPerComponent: 8,
                                  bytesPerRow: n * 4, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)
        else { throw CoverError.image }
        let bounds = CGRect(x: 0, y: 0, width: n, height: n)
        ctx.setFillColor(red: 0, green: 0, blue: 0, alpha: 1)
        ctx.fill(bounds)
        let scale = CGFloat(n) / CGFloat(max(image.width, image.height))
        let width = CGFloat(image.width) * scale, height = CGFloat(image.height) * scale
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: (bounds.width-width)/2, y: (bounds.height-height)/2,
                                  width: width, height: height))
        guard let base = ctx.data else { throw CoverError.image }
        let rgba = base.assumingMemoryBound(to: UInt8.self)
        var output = Data(count: format.size)
        output.withUnsafeMutableBytes { (out: UnsafeMutableRawBufferPointer) in
            for y in 0..<n {
                for x in 0..<n {
                    let i = (y * n + x) * 4
                    let pixel = (UInt16(rgba[i] >> 3) << 11) | (UInt16(rgba[i+1] >> 2) << 5) | UInt16(rgba[i+2] >> 3)
                    let dest = (y * format.stride + x) * 2
                    out[dest] = UInt8(truncatingIfNeeded: pixel)
                    out[dest+1] = UInt8(pixel >> 8)
                }
            }
        }
        return output
    }

    private static func record(_ tag: String, _ header: Int, _ children: [Chunk] = []) -> Chunk {
        let w = ByteWriter()
        w.appendMagic(tag)
        w.appendUInt32(UInt32(header))
        w.appendZeros(header - w.count)
        return Chunk(magic: tag, header: w.bytes, children: children, trailing: [], hasTotalLen: !Chunk.countHeaders.contains(tag))
    }

    private static func fresh() -> Chunk {
        var datasets = [Chunk]()
        for (index, tag) in ["mhli", "mhla", "mhlf"].enumerated() {
            let section = record("mhsd", 96, [record(tag, 92)])
            section.setU16(at: 12, UInt16(index + 1))
            datasets.append(section)
        }
        let root = record("mhfd", 132, datasets)
        root.setU32(at: 16, 6)
        root.setU32(at: 20, 3)
        root.setU32(at: 28, 100)
        root.setU32(at: 48, 1)
        return root
    }

    private static func thumbnail(_ format: Format, file: String, offset: Int64) -> Chunk {
        let string = record("mhod", 24)
        string.setU16(at: 12, 3)
        let w = ByteWriter()
        let path = (":" + file).utf16
        w.appendUInt32(UInt32(path.count * 2))
        w.appendUInt32(2)
        w.appendUInt32(0)
        for char in path { w.appendUInt16(char) }
        let padding = (4 - (w.count % 4)) % 4
        w.appendZeros(padding)
        string.setU8(at: 15, UInt8(padding))
        string.trailing = w.bytes

        let location = record("mhni", 76, [string])
        location.setU32(at: 12, 1)
        location.setU32(at: 16, format.id)
        location.setU32(at: 20, UInt32(offset))
        location.setU32(at: 24, UInt32(format.size))
        location.setU16(at: 32, UInt16(format.side))
        location.setU16(at: 34, UInt16(format.side))
        location.setU32(at: 40, UInt32(format.size))
        let object = record("mhod", 24)
        object.setU16(at: 12, 2)
        object.trailing = ChunkSerializer().serialize(location)
        return object
    }

    /// Keep a damaged prior slot permanently out of the allocation range. A
    /// missing or truncated ithmb must not accidentally acquire unrelated art.
    private struct Storage {
        var original: [String: Int64]
        var appends: [String: Data] = [:]
        var highWater: [String: Int64] = [:]
        var index: [UInt32: Int] = [:]

        init(sizes: [String: Int64], old: [ClassicImage]) {
            original = sizes
            for item in old {
                for t in item.thumbnails where !t.file.isEmpty {
                    let minimum = formats.first(where: { $0.id == t.formatID })?.size ?? 0
                    highWater[t.file] = max(highWater[t.file] ?? 0, t.offset + Int64(max(t.size, minimum)))
                }
            }
        }

        mutating func append(_ image: CGImage, format: Format) throws -> Chunk {
            let size = Int64(format.size)
            for number in (index[format.id] ?? 1)...9999 {
                let name = "F\(format.id)_\(number).ithmb"
                let base = original[name] ?? 0
                guard base >= (highWater[name] ?? 0), base <= 256_000_000, base % size == 0 else { continue }
                let offset = base + Int64(appends[name]?.count ?? 0)
                guard offset + size <= 256_000_000 else { continue }
                index[format.id] = number
                appends[name, default: Data()].append(try bitmap(image, format))
                return thumbnail(format, file: name, offset: offset)
            }
            throw CoverError.size
        }
    }

    /// Each dictionary key is the track's persistent DBID. Identical cover
    /// bytes share the same MHII record, as in iTunes on the Classic.
    public static func plan(database: Data?, fileSizes: [String: Int64], covers: [UInt64: Data],
                            tracks: ITunesDB) throws -> ClassicArtworkPlan {
        let root = try database.map(parse) ?? fresh()
        let table = try list(root, 1, "mhli")
        let registry = try list(root, 3, "mhlf")
        let old = try table.children.map(readImage)
        let requested = tracks.trackChunks.filter { covers[$0.u64(at: 0x70)] != nil }
        guard !covers.keys.contains(0), requested.count == covers.count,
              Set(requested.map { $0.u64(at: 0x70) }).count == requested.count,
              requested.allSatisfy({ $0.header.count >= 0x164 }) else { throw CoverError.tracks }
        guard !covers.isEmpty else {
            return ClassicArtworkPlan(database: database ?? Data(ChunkSerializer().serialize(root)), appends: [:], links: [:])
        }
        for f in formats {
            let matches = registry.children.filter { $0.magic == "mhif" && $0.u32(at: 16) == f.id }
            if let entry = matches.first {
                guard matches.count == 1, entry.u32(at: 20) == UInt32(f.size) else { throw CoverError.structure }
            } else {
                let entry = record("mhif", 124)
                entry.setU32(at: 16, f.id)
                entry.setU32(at: 20, UInt32(f.size))
                registry.children.append(entry)
            }
        }
        var occupied = Set(old.map(\.imageID))
        for t in tracks.trackChunks { occupied.insert(t.u32(at: 0x160)) }
        var next = max(root.u32(at: 28), 100)
        var files = Storage(sizes: fileSizes, old: old)
        var links = [UInt64: UInt32]()
        var unique = [Data: Chunk]()
        for track in requested {
            let dbid = track.u64(at: 0x70)
            guard let raw = covers[dbid] else { throw CoverError.tracks }
            if let reused = unique[raw] {
                reused.setU32(at: 56, reused.u32(at: 56) + 1)
                links[dbid] = reused.u32(at: 16)
                continue
            }
            guard unique.count < 1536 else { throw CoverError.size }
            guard let image = decode(raw) else { throw CoverError.image }
            while occupied.contains(next) && next < UInt32.max { next += 1 }
            guard next < UInt32.max else { throw CoverError.structure }
            let entry = record("mhii", 152)
            entry.setU32(at: 16, next)
            entry.setU64(at: 20, dbid)
            entry.setU32(at: 48, UInt32(raw.count))
            entry.setU32(at: 56, 1)
            entry.setU32(at: 60, 1)
            entry.setU64(at: 72, 0x7ff8_0000_0000_0000)
            entry.setU64(at: 80, 0x7ff8_0000_0000_0000)
            for f in formats { entry.children.append(try files.append(image, format: f)) }
            // The iTunes v6 catalog also includes a small auxiliary object.
            if root.u32(at: 16) >= 6 {
                let aux = record("mhod", 24)
                aux.setU16(at: 12, 6)
                let payload = record("mhaf", 96)
                payload.setU32(at: 8, 60)
                aux.trailing = payload.header
                entry.children.append(aux)
            }
            entry.setU32(at: 12, UInt32(entry.children.count))
            table.children.append(entry)
            unique[raw] = entry
            links[dbid] = next
            occupied.insert(next)
            next += 1
        }
        root.setU32(at: 28, next)
        let data = Data(ChunkSerializer().serialize(root))
        let check = try records(in: data)
        guard check.count == old.count + unique.count,
              check.suffix(unique.count).allSatisfy({ image in
                  image.thumbnails.count == formats.count && image.thumbnails.allSatisfy { t in
                      guard let bytes = files.appends[t.file] else { return false }
                      let start = fileSizes[t.file] ?? 0
                      return t.offset >= start && t.offset + Int64(t.size) <= start + Int64(bytes.count)
                  }
              }) else { throw CoverError.structure }
        // Only mutate the caller's tree after the complete plan has validated.
        for track in requested {
            let dbid = track.u64(at: 0x70)
            guard let id = links[dbid], let raw = covers[dbid] else { throw CoverError.tracks }
            try link(imageID: id, originalSize: UInt32(raw.count), to: track)
        }
        return ClassicArtworkPlan(database: data, appends: files.appends, links: links)
    }
}
