import Foundation

private enum MusicTextError: LocalizedError {
    case unsupported
    var errorDescription: String? { "Не удалось безопасно обновить теги трека в iTunesDB." }
}

public extension Chunk {
    func musicText(_ field: UInt32) -> String? {
        children.first { $0.magic == "mhod" && $0.u32(at: 12) == field }.flatMap(decodeMHODString)
    }

    /// Edit one known string object, leaving the rest of MHIT (including artwork,
    /// identifiers, statistics and unknown fields) in its original form.
    func replaceMusicText(_ field: UInt32, with value: String?) throws {
        guard magic == "mhit", header.count >= 16, [1,3,4,22,23,27,28,29].contains(field),
              children.count == Int(u32(at: 12)) else { throw MusicTextError.unsupported }
        let matches = children.indices.filter { children[$0].magic == "mhod" && children[$0].u32(at: 12) == field }
        guard matches.count <= 1 else { throw MusicTextError.unsupported }
        if let value {
            guard !value.contains("\0"), value.utf16.count <= 32_767 else { throw MusicTextError.unsupported }
            let fresh = TrackBuilder.makeStringMHOD(type: .title, value)
            fresh.setU32(at: 12, field)
            if let index = matches.first {
                let item = children[index]
                guard let old = decodeMHODString(item), item.trailing.count == 16 + Int(le32(item.trailing, 4))
                else { throw MusicTextError.unsupported }
                if old == value { return }
                // Preserve encoding flags and the auxiliary words around the byte count.
                item.trailing.replaceSubrange(4..<8, with: fresh.trailing[4..<8])
                item.trailing.replaceSubrange(16..., with: fresh.trailing.dropFirst(16))
            } else {
                children.append(fresh)
            }
        } else if let index = matches.first {
            guard decodeMHODString(children[index]) != nil else { throw MusicTextError.unsupported }
            children.remove(at: index)
        }
        setU32(at: 12, UInt32(children.count))
        guard musicText(field) == value else { throw MusicTextError.unsupported }
    }
}
