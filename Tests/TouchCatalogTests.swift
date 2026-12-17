import Foundation
import MinpodKit
import zlib
import UniformTypeIdentifiers

enum TouchCatalogTests {
    private enum Failure: Error { case fixture, mismatch, acceptedCorruption }

    static let thumbnails: TouchCovers.Read = { ids in
        guard ids.count <= 32, Set(ids).count == ids.count, !ids.contains(0) else { throw Failure.fixture }
        var buffer = Data()
        for id in ids {
            let bytes = try SampleAlbums.poster(Int(id % 7), format: .jpeg)
            for value in [id, UInt32(bytes.count)] {
                withUnsafeBytes(of: value.littleEndian) { buffer.append(contentsOf: $0) }
            }
            buffer.append(bytes)
        }
        return buffer
    }

    static func coverTests() async throws {
        let pair = try thumbnails([2, 7])
        guard TouchCovers.decode(pair, requested: [2, 7])[7]?.width == 128,
              TouchCovers.decode(pair, requested: [2]).isEmpty,
              TouchCovers.decode(pair + pair, requested: [2, 7]).isEmpty,
              TouchCovers.decode(pair.dropLast(), requested: [2, 7]).isEmpty,
              TouchCovers.decode(Data(repeating: 255, count: 8), requested: [.max]).isEmpty
        else { throw Failure.acceptedCorruption }
        let source = TouchCovers(read: thumbnails)
        async let first = source.image(7)
        async let second = source.image(7)
        let (a, b) = await (first, second)
        guard a != nil, a === b, await source.image(0) == nil else { throw Failure.mismatch }
        print("PASS · iPod touch JPEG framing, invalid records, cache")
    }

    // Feed the helper's catalog envelope directly. No USB or MobileDevice calls.
    private static func checkGenerations(_ database: Data, songs: [Track]) throws {
        let header = Data("PDT1".utf8)
        let examples: [(UInt8, String?)] = [(0,nil), (5,"iPod5,1"), (6,"iPod7,1"), (7,"iPod9,1")]
        for (number, model) in examples {
            let frame = Data([0]) + header + Data([number]) + database
            let library = try TouchMedia.catalog(frame.dropFirst())
            let detail = TouchMedia.detail(0x12aa, model: library.device.modelNumber)
            guard library.isTouch, library.readOnly != nil, library.undo == nil,
                  library.device.modelNumber == model, library.device.serialNumber == nil,
                  library.device.firewireGUID == nil, library.songs == songs,
                  library.fingerprint == PodStore.digest(database),
                  (number == 0 ? detail == nil : detail?.hasPrefix(String(number)) == true)
            else { throw Failure.mismatch }
        }
        guard TouchMedia.detail(0x12aa) == nil,
              TouchMedia.detail(0x12aa, model: "iPhone7,1") == nil,
              TouchMedia.detail(0x129e, model: "iPod7,1") == TouchMedia.detail(0x129e),
              TouchMedia.detail(0x129e)?.hasPrefix("4") == true else { throw Failure.mismatch }
        let malformed = [Data(), header, header + Data([5]), database,
                         Data("PDT2".utf8) + Data([6]) + database, header + Data([8]) + database]
        for packet in malformed {
            guard (try? TouchMedia.catalog(packet)) == nil else { throw Failure.acceptedCorruption }
        }
    }

    static func run() throws {
        let headerSize = 0x134
        func chunk(_ tag: String, _ length: Int, _ children: [Chunk] = []) -> Chunk {
            let bytes = ByteWriter()
            bytes.appendMagic(tag)
            bytes.appendUInt32(UInt32(length))
            bytes.appendZeros(length - bytes.count)
            return Chunk(magic: tag, header: bytes.bytes, children: children, trailing: [], hasTotalLen: tag != "mhlt")
        }
        func text(_ kind: MHODType, _ value: String) -> Chunk {
            let item = chunk("mhod", 24)
            let body = ByteWriter()
            body.appendUInt32(1)
            body.appendUInt32(UInt32(value.utf16.count * 2))
            body.appendZeros(8)
            for unit in value.utf16 { body.appendUInt16(unit) }
            item.setU32(at: 12, kind.rawValue)
            item.trailing = body.bytes
            return item
        }
        func track(_ id: UInt32, _ type: UInt32, path: String? = nil) -> Chunk {
            var fields = [text(.title, "Песня \(id)"), text(.artist, "Пример"), text(.album, "Январь")]
            if let path { fields.append(text(.location, path)) }
            let record = chunk("mhit", 0x184, fields)
            record.setU32(at: 12, UInt32(fields.count))
            record.setU32(at: 16, id)
            record.setU64(at: 0x70, 1000 + UInt64(id))
            record.setU32(at: 0xd0, type)
            return record
        }
        let feed = chunk("mhod", 24)
        feed.setU32(at: 12, 16)
        feed.trailing = Array("example.invalid/feed".utf8)
        let episode = track(9, 0)
        episode.children.append(feed)
        episode.setU32(at: 12, UInt32(episode.children.count))
        let source = [track(1, 1), track(2, 0), track(3, 1, path: ":iTunes_Control:Music:F00:TUNE.m4p"),
                      track(4, 4), track(5, 5), track(6, 8), track(7, 0x20), track(8, 0x100000), episode]
        let list = chunk("mhlt", 92, source)
        let dataset = chunk("mhsd", 96, [list])
        dataset.setU32(at: 12, 1)
        let root = chunk("mhbd", headerSize, [dataset])
        root.setU32(at: 20, 1)
        // Make the stream cross an output buffer boundary.
        root.trailing = [UInt8](repeating: 0, count: 70_000)
        let db = ITunesDB(root: root, sourceBytes: [])
        let plain = Data(db.serialize())
        let songs = try TouchCatalog.songs(from: plain)
        guard songs.map(\.id) == [1, 2, 3], songs[0].title == "Песня 1", songs[0].ipodPath.isEmpty,
              songs[1].album == "Январь", songs[2].dbid == 1003 else { throw Failure.mismatch }

        var length = compressBound(uLong(plain.count - headerSize))
        var body = [UInt8](repeating: 0, count: Int(length))
        let status = plain.withUnsafeBytes { input in
            compress2(&body, &length, input.bindMemory(to: UInt8.self).baseAddress?.advanced(by: headerSize),
                      uLong(plain.count - headerSize), Z_BEST_SPEED)
        }
        guard status == Z_OK else { throw Failure.fixture }
        func replace(_ data: inout Data, at index: Int, with value: UInt32) {
            var word = value.littleEndian
            withUnsafeBytes(of: &word) { data.replaceSubrange(index..<(index + 4), with: $0) }
        }
        var packed = Data(plain.prefix(headerSize))
        packed[0xa8] = 1
        packed.append(contentsOf: body.prefix(Int(length)))
        replace(&packed, at: 8, with: UInt32(packed.count))
        guard try TouchCatalog.songs(from: packed) == songs,
              try TouchCatalog.songs(from: (Data([0]) + packed).dropFirst()) == songs
        else { throw Failure.mismatch }
        try checkGenerations(plain, songs: songs)
        try checkGenerations(packed, songs: songs)

        func reject(_ invalid: Data) throws {
            do { _ = try TouchCatalog.songs(from: invalid) } catch { return }
            throw Failure.acceptedCorruption
        }
        try reject(Data())
        try reject(plain.dropLast())
        var changed = packed
        changed[changed.count - 1] ^= 1
        try reject(changed)
        changed = packed.dropLast()
        replace(&changed, at: 8, with: UInt32(changed.count))
        try reject(changed)
        changed = packed + Data([0])
        replace(&changed, at: 8, with: UInt32(changed.count))
        try reject(changed)
        changed = packed
        replace(&changed, at: 4, with: .max)
        try reject(changed)
        list.children = []
        guard try TouchCatalog.songs(from: Data(db.serialize())).isEmpty else { throw Failure.mismatch }
    }
}
