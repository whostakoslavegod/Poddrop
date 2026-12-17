import Foundation
import MinpodKit

/// USB sessions use a non-file URL for list identity. A touch is never a PodStore destination.
extension Library {
    var isTouch: Bool { device.mountPoint.scheme == "poddrop-touch" }
}

enum TouchMedia {
    static func detail(_ pid: UInt16, model: String? = nil) -> String? {
        switch (pid, model) {
        case (0x1291, _): return tr("1-е поколение", "1st generation")
        case (0x1293, _): return tr("2-е поколение", "2nd generation")
        case (0x1299, _): return tr("3-е поколение", "3rd generation")
        case (0x129e, _): return tr("4-е поколение", "4th generation")
        case (0x12aa, "iPod5,1"): return tr("5-е поколение", "5th generation")
        case (0x12aa, "iPod7,1"): return tr("6-е поколение", "6th generation")
        case (0x12aa, "iPod9,1"): return tr("7-е поколение", "7th generation")
        default: return nil
        }
    }

    // The catalog helper prefixes trusted, read-only results with a versioned
    // generation byte. Fingerprint only the original database, as before.
    static func catalog(_ packet: Data) throws -> Library {
        guard packet.count >= 5, packet.starts(with: "PDT1".utf8) else { throw PodError(message(11)) }
        let model: String?
        switch packet[packet.startIndex + 4] {
        case 0: model = nil
        case 5: model = "iPod5,1"
        case 6: model = "iPod7,1"
        case 7: model = "iPod9,1"
        default: throw PodError(message(11))
        }
        let bytes = Data(packet.dropFirst(5))
        return try makeSnapshot(product: 0x12AA, songs: TouchCatalog.songs(from: bytes),
                                fingerprint: PodStore.digest(bytes), model: model)
    }

    static func message(_ code: Int32) -> String {
        let manager: String
        if #available(macOS 10.15, *) { manager = "Finder" } else { manager = "iTunes" }
        return switch code {
        case 3: tr("На этом Mac недоступна служба подключения iPod touch. Откройте плеер в \(manager).", "The iPod touch connection service is unavailable on this Mac. Open the device in \(manager).")
        case 4: tr("Проверьте подключение iPod touch по USB и повторите попытку.", "Check the USB connection to your iPod touch and try again.")
        case 5: tr("Для просмотра оставьте подключённым один iPod touch.", "Connect only one iPod touch to view its library.")
        case 7, 8, 9: tr("Разблокируйте iPod touch. Подтвердите доверие в \(manager) и на плеере, если появится запрос, затем повторите попытку.", "Unlock your iPod touch. If prompted, select Trust in \(manager) and on the device, then try again.")
        case 10: tr("На этом iPod touch нет доступной базы iTunes. Управлять музыкой можно в \(manager).", "No iTunes database is available on this iPod touch. You can manage music in \(manager).")
        case 11: tr("Формат или размер медиатеки iPod touch не поддерживается. Откройте плеер в \(manager).", "This iPod touch library has an unsupported format or size. Open the device in \(manager).")
        case 14: tr("iPod touch не ответил вовремя. Разблокируйте плеер и повторите попытку.", "The iPod touch didn’t respond in time. Unlock it and try again.")
        default: tr("Не удалось прочитать данные iPod touch. Дождитесь окончания синхронизации в \(manager) и повторите попытку.", "Couldn’t read the iPod touch. Wait for syncing in \(manager) to finish and try again.")
        }
    }

    // Isolate the system MobileDevice framework from the UI. The auxiliary
    // process accepts only fixed music data requests and never writes to the device.
    static func read(_ arguments: [String] = []) throws -> Data {
        try checkPodCancellation()
        guard let executable = Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent("PoddropTouch"),
              FileManager.default.isExecutableFile(atPath: executable.path) else { throw PodError(message(3)) }
        let job = Process(), pipe = Pipe()
        job.executableURL = executable
        job.arguments = arguments
        job.standardOutput = pipe
        job.standardError = FileHandle.nullDevice
        job.standardInput = FileHandle.nullDevice
        do { try job.run() } catch { throw PodError(message(3)) }
        let bytes = pipe.fileHandleForReading.readDataToEndOfFile()
        job.waitUntilExit()
        try checkPodCancellation()
        guard job.terminationReason == .exit, job.terminationStatus == 0, !bytes.isEmpty else {
            throw PodError(message(job.terminationStatus))
        }
        return bytes
    }

    static func library(_ product: UInt16) throws -> Library {
        guard TouchUSB.products.contains(product) else { throw PodError(message(11)) }
        if product == 0x12AA { return try catalog(read(["catalog"])) }
        let bytes = try read()
        return try snapshot(product: product, songs: TouchCatalog.songs(from: bytes), fingerprint: PodStore.digest(bytes))
    }

    static func snapshot(product: UInt16, songs: [Track], fingerprint: String) throws -> Library {
        try makeSnapshot(product: product, songs: songs, fingerprint: fingerprint, model: nil)
    }

    private static func makeSnapshot(product: UInt16, songs: [Track], fingerprint: String, model: String?) throws -> Library {
        guard TouchUSB.products.contains(product), Set(songs.map(\.id)).count == songs.count else {
            throw PodError(message(11))
        }
        let device = IPodDevice(mountPoint: URL(string: "poddrop-touch://usb/\(product)")!,
                                volumeName: "iPod touch", firewireGUID: nil, modelNumber: model,
                                serialNumber: nil, family: .unknown)
        return Library(device: device, fingerprint: fingerprint, songs: songs, folders: [:],
                       readOnly: tr("Только просмотр", "Read-only"), undo: nil, capacity: 0, free: 0)
    }
}
