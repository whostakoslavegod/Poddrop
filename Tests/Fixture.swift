import Foundation
import MinpodKit

/// A synthetic Classic library for a fresh temporary directory. The audio files
/// are distinct byte patterns for testing copies, deletions and restores.
enum Fixture {
    static func make(at root: URL) throws -> IPodDevice {
        let guid = "000A2700123456AB"
        let device = IPodDevice(mountPoint: root, volumeName: "Test iPod", firewireGUID: guid,
                                modelNumber: "MB029", serialNumber: "TEST0000001", family: .classic6)
        let music = device.musicDir.appendingPathComponent("F00")
        for dir in [device.deviceDir, device.iTunesDir, music] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        let info = "FirewireGuid: 0x\(guid)\nModelNumStr: MB029\npszSerialNumber: TEST0000001\n"
        try Data(info.utf8).write(to: device.sysInfoURL, options: .withoutOverwriting)

        let tracks = chunk("mhlt", 0x5C)
        func add(_ id: UInt32, _ name: String, _ artist: String, _ album: String,
                 _ title: String, _ number: UInt32, _ total: UInt32) throws {
            let audio = Data(repeating: UInt8(id), count: 1024 + Int(id))
            try audio.write(to: music.appendingPathComponent(name), options: .withoutOverwriting)
            let track = chunk("mhit", 0x184, [
                string(.title, title), string(.artist, artist), string(.album, album),
                string(.filetype, "MPEG audio file"), string(.location, ":iPod_Control:Music:F00:\(name)")
            ])
            track.setU32(at: 0x0C, UInt32(track.children.count))
            track.setU32(at: 0x10, id)
            track.setU32(at: 0x14, 1)
            track.setU32(at: 0x24, UInt32(audio.count))
            track.setU32(at: 0x28, 180_000)
            track.setU32(at: 0x2C, number)
            track.setU32(at: 0x30, total)
            track.setU32(at: 0x38, 192)
            track.setU32(at: 0x3C, 44_100 << 16)
            track.setU32(at: 0x88, Float(44_100).bitPattern)
            track.setU64(at: 0xBC, 180 * 44_100)
            track.setU32(at: 0xD0, 1) // audio
            let dbid = 0x1122334400000000 + UInt64(id)
            track.setU64(at: 0x70, dbid)
            track.setU64(at: 0xA8, dbid)
            tracks.children.append(track)
        }
        let atlas = tr("Атлас", "Atlas"), shore = tr("Берег", "Shore")
        try add(101, "ABCD.mp3", atlas, shore, tr("Прилив", "High Tide"), 1, 2)
        try add(102, "EFGH.mp3", atlas, shore, tr("Отлив", "Low Tide"), 2, 2)
        try add(103, "IJKL.mp3", tr("Вектор", "Vector"), tr("Север", "North"), tr("Полюс", "Pole"), 1, 1)

        let master = playlist("Test iPod", id: 501, tracks: [101, 102, 103], master: true)
        let favorites = playlist(tr("В пути", "On the Road"), id: 502, tracks: [101, 103], master: false)
        let lists = chunk("mhlp", 0x5C, [master, favorites])
        let header = chunk("mhbd", 0xF4)
        for table in [tracks, lists, lists.deepCopy()] {
            let dataset = chunk("mhsd", 0x60, [table])
            dataset.setU32(at: 12, UInt32(header.children.count + 1))
            header.children.append(dataset)
        }
        header.setU32(at: 12, 1)
        header.setU32(at: 16, 0x19)
        header.setU32(at: 20, UInt32(header.children.count))
        header.setU64(at: 24, 0x1122334455667788)
        let db = ITunesDB(root: header, sourceBytes: [])
        db.rebuildIndexes()
        var bytes = db.serialize()
        try ChecksumScheme.hash58.apply(to: &bytes, firewireGUID: guid)
        try Data(bytes).write(to: device.iTunesDBURL, options: .withoutOverwriting)
        return device
    }

    private static func chunk(_ magic: String, _ length: Int, _ children: [Chunk] = []) -> Chunk {
        let header = ByteWriter()
        header.appendMagic(magic)
        header.appendUInt32(UInt32(length))
        header.appendZeros(length - header.count)
        return Chunk(magic: magic, header: header.bytes, children: children, trailing: [],
                     hasTotalLen: !Chunk.countHeaders.contains(magic))
    }

    private static func string(_ type: MHODType, _ value: String) -> Chunk {
        let object = chunk("mhod", 24)
        object.setU32(at: 12, type.rawValue)
        let payload = ByteWriter()
        payload.appendUInt32(1)
        payload.appendUInt32(UInt32(value.utf16.count * 2))
        payload.appendUInt32(1)
        payload.appendUInt32(0)
        for unit in value.utf16 { payload.appendUInt16(unit) }
        object.trailing = payload.bytes
        return object
    }

    private static func playlist(_ name: String, id: UInt64, tracks: [UInt32], master: Bool) -> Chunk {
        let list = chunk("mhyp", 0x6C, [string(.title, name)])
        if master {
            list.setU8(at: 0x14, 1)
            // rebuildIndexes expands these sort keys into full indexes and jump tables.
            for key: UInt8 in [3, 4, 5, 7, 18] {
                for type: UInt32 in [52, 53] {
                    let index = chunk("mhod", 24)
                    index.setU32(at: 12, type)
                    index.trailing = [key, 0, 0, 0]
                    list.children.append(index)
                }
            }
        }
        list.setU32(at: 0x0C, UInt32(list.children.count))
        list.setU32(at: 0x10, UInt32(tracks.count))
        list.setU64(at: 0x1C, id)
        for (position, trackID) in tracks.enumerated() {
            let order = chunk("mhod", 24)
            order.setU32(at: 12, MHODType.playlistIndex.rawValue)
            order.trailing = [UInt8(position)] + Array(repeating: 0, count: 19)
            let item = chunk("mhip", 0x4C, [order])
            item.setU32(at: 0x0C, 1)
            item.setU32(at: 0x18, trackID)
            list.children.append(item)
        }
        return list
    }
}
