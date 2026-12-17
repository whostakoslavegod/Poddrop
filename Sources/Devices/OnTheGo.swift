import Foundation
import MinpodKit

/// OTGPlaylistInfo stores zero-based positions in the complete MHIT list,
/// including videos and podcasts. Repeated entries are intentional.
enum OnTheGo {
    private static var invalid: PodError {
        PodError(tr("Не удалось сверить плейлист On-The-Go с медиатекой. Завершите синхронизацию и обновите список.",
                    "Couldn’t match the On-The-Go playlist to the library. Finish syncing and reload."))
    }

    static func update(_ data: Data, original: ITunesDB, edited: ITunesDB) throws -> Data {
        guard !data.isEmpty else { return data }
        // libgpod process_OTG_file recognizes both native and reversed headers.
        let reversed = data.starts(with:"ophm".utf8)
        guard data.count >= 20, reversed || data.starts(with:"mhpo".utf8) else { throw invalid }
        return try data.withUnsafeBytes { bytes in
            func word(_ offset: Int) -> Int {
                let raw = bytes.loadUnaligned(fromByteOffset:offset,as:UInt32.self)
                return Int(reversed ? UInt32(bigEndian:raw) : UInt32(littleEndian:raw))
            }
            let header = word(4), length = word(8), count = word(12)
            guard header >= 20, header <= bytes.count, length >= 4,
                  (bytes.count-header) / length == count, (bytes.count-header) % length == 0 else {
                throw invalid
            }
            let before = original.trackChunks, after = edited.trackChunks
            var slots = [UInt32:Int]()
            for (slot,track) in after.enumerated() {
                let id = track.u32(at:16)
                guard id != 0, slot <= UInt32.max, slots.updateValue(slot,forKey:id) == nil else { throw invalid }
            }
            var seen = Set<UInt32>()
            let mapping = try before.map { track -> Int? in
                let id = track.u32(at:16)
                guard id != 0, seen.insert(id).inserted else { throw invalid }
                // A replacement may reuse a deleted song's local track number.
                guard let slot = slots[id], after[slot].u64(at:0x70) == track.u64(at:0x70) else { return nil }
                return slot
            }
            var output = Data(bytes.prefix(header))
            output.reserveCapacity(data.count)
            var kept: UInt32 = 0
            for offset in stride(from:header,to:bytes.count,by:length) {
                let old = word(offset)
                guard mapping.indices.contains(old) else { throw invalid }
                guard let new = mapping[old] else { continue }
                let value = reversed ? UInt32(new).bigEndian : UInt32(new).littleEndian
                withUnsafeBytes(of:value) { output.append(contentsOf:$0) }
                output.append(contentsOf:bytes[(offset+4)..<(offset+length)])
                kept += 1
            }
            let value = reversed ? kept.bigEndian : kept.littleEndian
            withUnsafeBytes(of:value) { output.replaceSubrange(12..<16,with:$0) }
            return output
        }
    }
}
