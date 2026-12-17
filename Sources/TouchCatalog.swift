import Foundation
import MinpodKit
import zlib

/// Read-only snapshot. An iTunesCDB retains the mhbd header and compresses the
/// following datasets together in one zlib stream. No device file is changed.
enum TouchCatalog {
    private static let maxCompressed = 64 * 1024 * 1024
    private static let maxExpanded = 128 * 1024 * 1024

    private enum Failure: LocalizedError {
        case invalid, tooLarge
        var errorDescription: String? {
            switch self {
            case .invalid: return tr("Не удалось прочитать медиатеку iPod. Проверьте, завершена ли синхронизация.", "Couldn’t read the iPod library. Make sure syncing has finished.")
            case .tooLarge: return tr("Медиатека iPod слишком велика для просмотра.", "The iPod library is too large to display.")
            }
        }
    }

    // Both touch and disk-based nano models can use compressed catalogs.
    static func catalogData(_ data: Data) throws -> Data {
        guard data.count <= maxExpanded else { throw Failure.tooLarge }
        guard data.count >= 24, data.starts(with: "mhbd".utf8) else { throw Failure.invalid }
        func word(_ offset: Int) -> Int {
            data.withUnsafeBytes {
                Int(UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self)))
            }
        }
        let header = word(4)
        guard header >= 24, header <= data.count - 12, word(8) == data.count else { throw Failure.invalid }
        let payload = data.dropFirst(header)
        if payload.starts(with: "mhsd".utf8) {
            return data
        }
        guard header > 0xa8 else { throw Failure.invalid }
        guard data.count <= maxCompressed else { throw Failure.tooLarge }
        return try expanded(data, header: header)
    }

    static func songs(from data: Data) throws -> [Track] {
        let bytes = try catalogData(data)
        guard let db = try? ITunesDB.parse(bytes), db.root.byteLength == bytes.count,
              let list = db.trackListHeader, list.u32(at: 8) == list.children.count,
              list.children.allSatisfy({ $0.magic == "mhit" && $0.header.count >= 0x78 })
        else { throw Failure.invalid }
        // A touch can omit the location entirely. Use media flags instead of
        // the Classic audio extension whitelist, including for protected music.
        let otherMedia: UInt32 = 0x000e  // movie, podcast, audiobook
            | 0x0060                     // music video, TV
            | 0x1c000                    // ringtone, rental, iTunes Extras
            | 0xf00000                   // memo, iTunes U, EPUB, PDF
        return zip(db.tracks, list.children).compactMap { track, record in
            // Legacy episodes can carry a podcast URL or RSS feed without the media flag.
            guard track.mediaType & otherMedia == 0,
                  !record.children.contains(where: {
                      $0.magic == "mhod" && (15...16).contains($0.u32(at: 12)) && !$0.trailing.isEmpty
                  }),
                  !track.ipodPath.isEmpty || !track.title.isEmpty || !track.artist.isEmpty ||
                  !track.album.isEmpty || !track.albumArtist.isEmpty else { return nil }
            return track
        }
    }

    private static func expanded(_ data: Data, header: Int) throws -> Data {
        var stream = z_stream()
        guard inflateInit_(&stream, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK
        else { throw Failure.invalid }
        defer { inflateEnd(&stream) }
        var output = Data(data.prefix(header))
        var block = [UInt8](repeating: 0, count: 64 * 1024)
        try data.withUnsafeBytes { source in
            guard let start = source.bindMemory(to: UInt8.self).baseAddress else { throw Failure.invalid }
            stream.next_in = UnsafeMutablePointer(mutating: start.advanced(by: header))
            stream.avail_in = uInt(data.count - header)
            try block.withUnsafeMutableBufferPointer { buffer in
                while true {
                    stream.next_out = buffer.baseAddress
                    stream.avail_out = uInt(buffer.count)
                    let status = inflate(&stream, Z_NO_FLUSH)
                    guard status == Z_OK || status == Z_STREAM_END else { throw Failure.invalid }
                    let written = buffer.count - Int(stream.avail_out)
                    guard written <= maxExpanded - output.count else { throw Failure.tooLarge }
                    output.append(contentsOf: buffer.prefix(written))
                    if status == Z_STREAM_END { break }
                    guard written > 0 else { throw Failure.invalid }
                }
            }
        }
        guard stream.avail_in == 0, output.dropFirst(header).starts(with: "mhsd".utf8)
        else { throw Failure.invalid }
        output[0xa8] = 0
        var size = UInt32(output.count).littleEndian
        withUnsafeBytes(of: &size) { output.replaceSubrange(8..<12, with: $0) }
        return output
    }
}
