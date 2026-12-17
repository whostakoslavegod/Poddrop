import Foundation
import MinpodKit

extension PlayerLook {
    func modelName(partNumber: String?) -> String {
        switch body {
        case .original: return "iPod 1G / 2G"
        case .original3: return "iPod 3G"
        case .original4: return "iPod 4G"
        case .photo: return "iPod photo"
        case .video:
            let part = (partNumber ?? "").uppercased()
            if ["A444","A446","A448","A450","A664"].contains(where:{ part.contains($0) }) { return "iPod video 5.5G" }
            if ["A002","A003","A146","A147","A452"].contains(where:{ part.contains($0) }) { return "iPod video 5G" }
            return "iPod video 5G / 5.5G"
        case .nano1,.nano2,.nano3,.nano4,.nano5,.nano6,.nano7,.shuffle1,.shuffle2,.shuffle3,.shuffle4:
            return title + " " + body.rawValue.suffix(1) + "G"
        default: return title
        }
    }
}

extension PlayerLook.Body {
    var supportsLayout: Bool { self == .classic }
    var supportsArtworkRepair: Bool { self == .classic || self == .nano3 }
    var supportsGrouping: Bool { permitsDiskEdits && !sqliteCatalog && !shadowCatalog }

    var diskConnection: String {
        let format = sqliteCatalog ? "iTunesCDB + SQLite" : (shadowCatalog ? "iTunesDB + iTunesSD" : "iTunesDB")
        return tr("Съёмный диск, ", "Mounted disk, ") + format
    }

    var sqliteCatalog: Bool { [.nano5,.nano6,.nano7].contains(self) }
    var shadowCatalog: Bool { [.shuffle1,.shuffle2,.shuffle3,.shuffle4].contains(self) }

    /// The identifiers on a copied SysInfo file and the physical USB product
    /// must agree. IPodFamily alone does not distinguish a nano from a Classic.
    static func diskModel(_ device:IPodDevice, usb:UInt16?) -> Self {
        let model = PlayerLook.part(device.modelNumber)?.body
        let actual = PlayerLook.identify(model:nil,usb:usb).body
        if let model, actual != .unknown, model != actual { return .unknown }
        let body = actual != .unknown ? actual : model ?? (device.family == .video ? .video : .unknown)
        if device.family == .video && body != .video { return .unknown }
        return body
    }

    var permitsDiskEdits: Bool { self != .unknown && self != .touch }
}

extension PodStore {
    var isMountedPlayer: Bool {
        let root = device.mountPoint.standardizedFileURL
        guard root.deletingLastPathComponent().path == "/Volumes",
              let volume = try? root.resourceValues(forKeys:[.isVolumeKey,.volumeIsInternalKey,.volumeIsEjectableKey])
        else { return false }
        return volume.isVolume == true && volume.volumeIsInternal != true && volume.volumeIsEjectable == true
    }

    /// The UI may browse a folder copy. Only a connected player or an
    /// app-created demo is a valid target for edits from either app.
    func openLibrary(appearance: PlayerLook, demo: Bool) throws -> Library {
        guard hasMusicIndex else { throw PodError.invalid }
        var library = try listeningLibrary()
        if !demo && library.readOnly == nil &&
            (!deviceBody.permitsDiskEdits || !isMountedPlayer || appearance.body != deviceBody) {
            library.readOnly = tr("Для изменения медиатеки подключите сам iPod.",
                                  "Connect the iPod itself to edit its library.")
        }
        return library
    }

    func checkConnectedPlayer(_ library: Library) throws {
        guard deviceBody.permitsDiskEdits, isMountedPlayer, device == library.device,
              IPodDetector().makeDevice(at:device.mountPoint) == device,
              PlayerLook.Body.diskModel(device,usb:PlayerUSB.productID(for:device.mountPoint)) == deviceBody
        else { throw PodError.changed }
    }


    var cdbURL: URL { device.iTunesDir.appendingPathComponent("iTunesCDB") }
    var isCDB: Bool { deviceBody.sqliteCatalog && fm.fileExists(atPath:cdbURL.path) }

    /// Preserve the physical CDB in sourceBytes for checksums, rollback and
    /// conflict checks. Only the working tree is expanded.
    func parseDeviceCatalog(_ raw:Data) throws -> ITunesDB {
        let expanded = deviceBody.sqliteCatalog ? try TouchCatalog.catalogData(raw) : raw
        guard expanded.starts(with:"mhbd".utf8), let db = try? ITunesDB.parse(expanded),
              db.root.header.count >= 0x68, db.roundTripsExactly(), let list = db.trackListHeader,
              list.children.count == Int(list.u32(at:8)),
              list.children.allSatisfy({ $0.magic == "mhit" && $0.header.count >= 0x9c }) else { throw PodError.invalid }
        return expanded == raw ? db : ITunesDB(root:db.root,sourceBytes:Array(raw))
    }

    func checksum(_ db:ITunesDB) throws -> DeviceChecksum {
        let scheme = ChecksumScheme(rawValue:db.root.u16(at:0x30))
        switch deviceBody {
        case .original,.original3,.original4,.photo,.mini,.video,.nano1,.nano2,
             .shuffle1,.shuffle2,.shuffle3,.shuffle4:
            guard scheme == ChecksumScheme.none else { throw DeviceChecksum.mismatch }
            return .unsigned
        case .nano3,.nano4,.classic:
            guard scheme == .hash58 else { throw DeviceChecksum.mismatch }
        case .nano5,.nano6,.nano7:
            guard db.root.header.count > 0xa8 else { throw PodError.invalid }
            let ab = deviceBody != .nano5
            if scheme == (ab ? .hashAB : .hash72) {
                guard !ab || db.root.header.count >= 0xe4 else { throw PodError.invalid }
                return try DeviceChecksum.verified(db.sourceBytes,ab:ab,guid:try deviceGUID())
            }
            guard !ab && scheme == .hash58 else { throw DeviceChecksum.mismatch }
        default:
            throw PodError(tr("Не удалось надёжно определить модель iPod. Доступен просмотр.",
                              "The iPod model couldn’t be confirmed. The library is read-only."))
        }
        let writer = DeviceChecksum.hash58(try checkedGUID())
        guard db.root.header.count >= 0x6c else { throw PodError.invalid }
        var copy = db.sourceBytes
        try writer.sign(&copy)
        guard copy == db.sourceBytes else { throw DeviceChecksum.mismatch }
        return writer
    }

    func checkedGUID() throws -> String {
        guard let value = device.firewireGUID, let bytes = Hash58.guidBytes(value),
              bytes.contains(where:{ $0 != 0 }) else {
            throw PodError(tr("Не удалось прочитать идентификатор iPod. Подключите плеер напрямую по USB.",
                              "Couldn’t read the iPod ID. Connect it directly via USB."))
        }
        return value
    }

    func deviceGUID() throws -> [UInt8] {
        guard let bytes = Hash58.guidBytes(try checkedGUID()) else { throw DeviceChecksum.mismatch }
        return bytes
    }

    func deviceOutput(_ db:ITunesDB, original:ITunesDB) throws -> Data {
        let writer = try checksum(original)
        var bytes = db.serialize()
        if deviceBody.sqliteCatalog {
            guard isCDB, original.sourceBytes[0xa8] == 1 else { throw PodError.changed }
            bytes = try DeviceChecksum.pack(bytes,header:db.root.header.count)
        }
        try writer.sign(&bytes)
        let result = Data(bytes)
        guard try checksum(parseDeviceCatalog(result)) == writer else { throw DeviceChecksum.mismatch }
        return result
    }

    func minimumRecord(_ db:ITunesDB) -> Int {
        var minimum = 0x9c
        if deviceBody == .video { minimum = 0xf4 }
        if deviceBody == .classic || deviceBody == .nano3 || deviceBody == .nano4 || deviceBody.sqliteCatalog {
            minimum = 0x104
        }
        if db.dataset(type:4) != nil { minimum = max(minimum,0x124) }
        if db.dataset(type:8) != nil { minimum = max(minimum,0x1e4) }
        return minimum
    }
}
