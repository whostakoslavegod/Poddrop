import Foundation
import MinpodKit

/// USB sessions use a non-file URL for list identity. A touch is never a PodStore destination.
extension Library {
    var isTouch: Bool { device.mountPoint.scheme == "poddrop-touch" }
}

enum TouchMedia {
    static func detail(_ pid: UInt16) -> String? {
        switch pid {
        case 0x1291: return tr("1-е поколение", "1st generation")
        case 0x1293: return tr("2-е поколение", "2nd generation")
        case 0x1299: return tr("3-е поколение", "3rd generation")
        case 0x129e: return tr("4-е поколение", "4th generation")
        default: return nil
        }
    }

    static func message(_ code: Int32) -> String {
        switch code {
        case 3: tr("На этом Mac недоступна служба подключения iPod touch. Откройте плеер в Finder.", "The iPod touch connection service is unavailable on this Mac. Open the device in Finder.")
        case 4: tr("Проверьте подключение iPod touch по USB и повторите попытку.", "Check the USB connection to your iPod touch and try again.")
        case 5: tr("Для просмотра оставьте подключённым один iPod touch.", "Connect only one iPod touch to view its library.")
        case 7, 8, 9: tr("Разблокируйте iPod touch. Подтвердите доверие в Finder и на плеере, если появится запрос, затем повторите попытку.", "Unlock your iPod touch. If prompted, select Trust in Finder and on the device, then try again.")
        case 10: tr("На этом iPod touch нет доступной базы iTunes. Управлять музыкой можно в Finder.", "No iTunes database is available on this iPod touch. You can manage music in Finder.")
        case 11: tr("Формат или размер медиатеки iPod touch не поддерживается. Откройте плеер в Finder.", "This iPod touch library has an unsupported format or size. Open the device in Finder.")
        case 14: tr("iPod touch не ответил вовремя. Разблокируйте плеер и повторите попытку.", "The iPod touch didn’t respond in time. Unlock it and try again.")
        default: tr("Не удалось прочитать данные iPod touch. Дождитесь окончания синхронизации в Finder и повторите попытку.", "Couldn’t read the iPod touch. Wait for syncing in Finder to finish and try again.")
        }
    }

    // Isolate the system MobileDevice framework from the UI. The auxiliary
    // process accepts only fixed music data requests and never writes to the device.
    static func read(_ arguments: [String] = []) throws -> Data {
        try Task.checkCancellation()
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
        try Task.checkCancellation()
        guard job.terminationReason == .exit, job.terminationStatus == 0, !bytes.isEmpty else {
            throw PodError(message(job.terminationStatus))
        }
        return bytes
    }

    static func library(_ product: UInt16) throws -> Library {
        let bytes = try read()
        return try snapshot(product: product, songs: TouchCatalog.songs(from: bytes), fingerprint: PodStore.digest(bytes))
    }

    static func snapshot(product: UInt16, songs: [Track], fingerprint: String) throws -> Library {
        guard TouchUSB.products.contains(product), Set(songs.map(\.id)).count == songs.count else {
            throw PodError(message(11))
        }
        let device = IPodDevice(mountPoint: URL(string: "poddrop-touch://usb/\(product)")!,
                                volumeName: "iPod touch", firewireGUID: nil, modelNumber: nil,
                                serialNumber: nil, family: .unknown)
        return Library(device: device, fingerprint: fingerprint, songs: songs, folders: [:],
                       readOnly: tr("iPod touch · Только просмотр", "iPod touch · Read-only"), undo: nil, capacity: 0, free: 0)
    }
}
