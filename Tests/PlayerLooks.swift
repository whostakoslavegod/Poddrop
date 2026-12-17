import Foundation

/// Synthetic part numbers and USB products only. No mounted device is required.
enum PlayerLooks {
    private static func check(_ condition: @autoclosure () -> Bool, line: Int = #line) throws {
        guard condition() else { throw PodError("PlayerLooks.swift, строка \(line)") }
    }

    static func run() throws {
        let cases: [(String, PlayerLook)] = [
            ("xMA002xx", PlayerLook(.video, .white)),
            ("C297", PlayerLook(.classic, .black)),
            ("MB029LL/A", PlayerLook(.classic, .silver)),
            ("  xB029ll/a\n", PlayerLook(.classic, .silver)),
            ("xMC297xx", PlayerLook(.classic, .black)),
            ("A1238", PlayerLook(.classic)),
            ("xA1366xx", PlayerLook(.nano6)),
            ("MA452", PlayerLook(.video, .u2)),
            ("A1236", PlayerLook(.nano3)),
            ("MB257", PlayerLook(.nano3, .red)),
            ("MC027", PlayerLook(.nano5, .silver)),
            ("M9436", PlayerLook(.mini, .blue)),
            ("A1373", PlayerLook(.shuffle4)),
            ("A2178", PlayerLook(.touch))
        ]
        for (code, expected) in cases {
            try check(PlayerLook.part(code) == expected)
            try check(PlayerLook.identify(model: code, usb: nil) == expected)
        }
        let invalid: [String?] = [nil, "", " ", "x...", "xxx", "MB02", "MB0299", "A9999", "MZ999", "unknown"]
        for code in invalid {
            try check(PlayerLook.part(code) == nil)
            try check(PlayerLook.identify(model: code, usb: 0xffff) == .unknown)
        }

        // A shared database signing scheme cannot distinguish a classic from a nano.
        // USB selects a body, never a color, when the restored disk disagrees.
        let products: [(UInt16, PlayerLook.Body)] = [
            (0x1201, .original3), (0x1203, .original4), (0x1204, .photo), (0x1205, .mini),
            (0x1209, .video), (0x120A, .nano1), (0x1260, .nano2), (0x1261, .classic),
            (0x1262, .nano3), (0x1263, .nano4), (0x1265, .nano5), (0x1266, .nano6),
            (0x1267, .nano7), (0x1300, .shuffle1), (0x1301, .shuffle2), (0x1302, .shuffle3),
            (0x1303, .shuffle4)
        ]
        for (product, body) in products {
            try check(PlayerLook.identify(model: nil, usb: product) == PlayerLook(body))
        }
        try check(PlayerLook.identify(model: nil, usb: 0x1202) == PlayerLook(.original))
        try check(PlayerLook.identify(model: "MB257", usb: 0x1261) == .classic)
        try check(PlayerLook.identify(model: "MB257", usb: 0x1262) == PlayerLook(.nano3, .red))
        try check(PlayerLook.identify(model: "MB029", usb: 0xffff) == PlayerLook(.classic, .silver))
        let connections: [UInt16] = [0x1261, 0x1262, 0x1209, 0x1261]
        let sequence = connections.map { PlayerLook.identify(model: "MC297", usb: $0) }
        let black = PlayerLook(.classic, .black)
        try check(sequence == [black, PlayerLook(.nano3), PlayerLook(.video), black])
        try colorPreferences()
    }

    private static func colorPreferences() throws {
        let suite = "Poddrop.PlayerLooks." + UUID().uuidString
        guard let defaults = UserDefaults(suiteName: suite) else { throw PodError.file }
        defer { defaults.removePersistentDomain(forName: suite) }

        let first = UUID().uuidString, second = UUID().uuidString
        let silver = PlayerLook(.classic, .silver)
        func appearance(_ id: String?, _ model: PlayerLook = PlayerLook(.classic, .silver)) -> PlayerAppearance {
            PlayerAppearance(model, volumeID: id, defaults: defaults)
        }

        var device = appearance(first)
        guard let key = device.preferenceKey else { throw PodError.file }
        try check(!key.contains(first) && device.look == silver && device.override == nil)
        device.setColor(.black, defaults: defaults)
        try check(device.automatic == silver && device.look == PlayerLook(.classic, .black))
        try check(appearance(first).look == device.look)
        try check(appearance(second).look == silver)
        let nano = appearance(first, PlayerLook(.nano3, .blue))
        try check(nano.preferenceKey != key && nano.look == PlayerLook(.nano3, .blue))

        device.setColor(.pink, defaults: defaults)
        try check(device.override == .black && appearance(first).override == .black)
        device.setColor(nil, defaults: defaults)
        try check(device.look == silver && defaults.object(forKey: key) == nil && appearance(first).override == nil)
        for invalid in ["pink", "unknown-finish"] {
            defaults.set(invalid, forKey: key)
            try check(appearance(first).look == silver && appearance(first).override == nil)
        }

        // A missing volume identity must not create one shared preference for every player.
        let before = defaults.persistentDomain(forName: suite) as NSDictionary?
        var transient = appearance(nil)
        try check(transient.preferenceKey == nil && appearance("").preferenceKey == nil)
        transient.setColor(.black, defaults: defaults)
        try check(appearance(nil).look == silver && appearance("").look == silver)
        try check((defaults.persistentDomain(forName: suite) as NSDictionary?) == before)
    }
}
