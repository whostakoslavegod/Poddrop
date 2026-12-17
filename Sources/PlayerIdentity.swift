import Foundation
import MinpodKit

/// Presentation only. IPodFamily describes signing schemes shared between different bodies.
struct PlayerLook: Equatable, Sendable {
    enum Body: String, CaseIterable {
        case original, original3, original4, photo, video, classic, mini
        case nano1, nano2, nano3, nano4, nano5, nano6, nano7
        case shuffle1, shuffle2, shuffle3, shuffle4, touch, unknown
    }

    enum Finish: String, CaseIterable {
        case silver, white, black, graphite, slate, spacegray, stainless
        case pink, red, orange, gold, yellow, green, blue, purple, u2

        var name: String {
            switch self {
            case .silver: tr("Серебристый", "Silver")
            case .white: tr("Белый", "White")
            case .black: tr("Чёрный", "Black")
            case .graphite: tr("Графитовый", "Graphite")
            case .slate: tr("Сланцевый", "Slate")
            case .spacegray: tr("Серый космос", "Space Gray")
            case .stainless: tr("Стальной", "Stainless Steel")
            case .pink: tr("Розовый", "Pink")
            case .red: tr("Красный", "Red")
            case .orange: tr("Оранжевый", "Orange")
            case .gold: tr("Золотистый", "Gold")
            case .yellow: tr("Жёлтый", "Yellow")
            case .green: tr("Зелёный", "Green")
            case .blue: tr("Голубой", "Blue")
            case .purple: tr("Фиолетовый", "Purple")
            case .u2: "U2"
            }
        }
    }

    let body: Body
    let finish: Finish?

    init(_ body: Body, _ finish: Finish? = nil) {
        self.body = body
        self.finish = finish
    }

    static let classic = PlayerLook(.classic)
    static let unknown = PlayerLook(.unknown)

    var title: String {
        switch body {
        case .classic: "iPod classic"
        case .video: "iPod video"
        case .mini: "iPod mini"
        case .photo: "iPod photo"
        case .nano1, .nano2, .nano3, .nano4, .nano5, .nano6, .nano7: "iPod nano"
        case .shuffle1, .shuffle2, .shuffle3, .shuffle4: "iPod shuffle"
        case .touch: "iPod touch"
        default: "iPod"
        }
    }

    var detail: String? {
        switch body {
        case .original: "Scroll Wheel / Touch Wheel"
        case .original3: "Dock Connector"
        case .original4: "Click Wheel"
        case .nano1, .shuffle1: tr("1-е поколение", "1st generation")
        case .nano2, .shuffle2: tr("2-е поколение", "2nd generation")
        case .nano3, .shuffle3: tr("3-е поколение", "3rd generation")
        case .nano4, .shuffle4: tr("4-е поколение", "4th generation")
        case .nano5: tr("5-е поколение", "5th generation")
        case .nano6: tr("6-е поколение", "6th generation")
        case .nano7: tr("7-е поколение", "7th generation")
        case .unknown: tr("Модель не определена", "Unknown model")
        default: nil
        }
    }

    // Case numbers and silhouettes – https://support.apple.com/en-us/103823
    private static let cases: [String: Body] = [
        "A1019": .original, "A1040": .original3, "A1059": .original4, "A1099": .photo,
        "A1136": .video, "A1238": .classic, "A1051": .mini,
        "A1137": .nano1, "A1199": .nano2, "A1236": .nano3, "A1285": .nano4,
        "A1320": .nano5, "A1366": .nano6, "A1446": .nano7,
        "A1112": .shuffle1, "A1204": .shuffle2, "A1271": .shuffle3, "A1373": .shuffle4,
        "A1213": .touch, "A1288": .touch, "A1319": .touch, "A1318": .touch, "A1367": .touch,
        "A1421": .touch, "A1509": .touch, "A1574": .touch, "A2178": .touch
    ]

    // Apple part numbers, grouped by enclosure and finish. Cross-checked against
    // https://github.com/strawberrymusicplayer/strawberry-libgpod/blob/master/src/itdb_device.c
    // https://theapplewiki.com/wiki/Models/iPod and https://everymac.com/systems/apple/ipod/
    private static let parts: [String: PlayerLook] = {
        var result = [String: PlayerLook]()
        func add(_ body: Body, _ color: Finish, _ codes: String) {
            for code in codes.split(separator: " ") {
                result[String(code)] = PlayerLook(body, color)
            }
        }
        add(.original, .white, "M8513 M8541 M8697 M8709 M8737 M8738 M8740 M8741")
        add(.original3, .white, "M8976 M8946 M8948 M9244 M9245 M9460")
        add(.original4, .white, "M9282 M9268")
        add(.original4, .u2, "M9787")
        add(.photo, .white, "M9585 M9586 M9829 M9830 MA079 MA215")
        add(.photo, .u2, "MA127")
        add(.video, .white, "MA002 MA003 MA444 MA448")
        add(.video, .black, "MA146 MA147 MA446 MA450")
        add(.video, .u2, "MA452 MA664")
        add(.classic, .silver, "MB029 MB145 MB562 MC293")
        add(.classic, .black, "MB147 MB150 MB565 MC297")
        add(.mini, .silver, "M9160 M9800 M9801")
        add(.mini, .green, "M9434 M9806 M9807")
        add(.mini, .pink, "M9435 M9804 M9805")
        add(.mini, .blue, "M9436 M9802 M9803")
        add(.mini, .gold, "M9437")
        add(.nano1, .white, "MA004 MA005 MA350")
        add(.nano1, .black, "MA099 MA107 MA352")
        add(.nano2, .silver, "MA477 MA426")
        add(.nano2, .blue, "MA428")
        add(.nano2, .green, "MA487")
        add(.nano2, .pink, "MA489")
        add(.nano2, .black, "MA497")
        add(.nano2, .red, "MA725 MA726")
        add(.nano3, .silver, "MA978 MA980")
        add(.nano3, .blue, "MB249")
        add(.nano3, .green, "MB253")
        add(.nano3, .pink, "MB453")
        add(.nano3, .black, "MB261")
        add(.nano3, .red, "MB257")
        add(.nano4, .silver, "MB480 MB598 MB903")
        add(.nano4, .blue, "MB651 MB732 MB905")
        add(.nano4, .pink, "MB654 MB735 MB907")
        add(.nano4, .purple, "MB657 MB739 MB909")
        add(.nano4, .orange, "MB660 MB742 MB911")
        add(.nano4, .green, "MB663 MB745 MB913")
        add(.nano4, .yellow, "MB666 MB748 MB915")
        add(.nano4, .red, "MB751 MB917")
        add(.nano4, .black, "MB754 MB918")
        add(.nano5, .silver, "MC027 MC060")
        add(.nano5, .black, "MC031 MC062")
        add(.nano5, .purple, "MC034 MC064")
        add(.nano5, .blue, "MC037 MC066")
        add(.nano5, .green, "MC040 MC068")
        add(.nano5, .yellow, "MC043 MC070")
        add(.nano5, .orange, "MC046 MC072")
        add(.nano5, .red, "MC049 MC074")
        add(.nano5, .pink, "MC050 MC075")
        add(.nano6, .silver, "MC525 MC526")
        add(.nano6, .graphite, "MC688 MC694")
        add(.nano6, .blue, "MC689 MC695")
        add(.nano6, .green, "MC690 MC696")
        add(.nano6, .orange, "MC691 MC697")
        add(.nano6, .pink, "MC692 MC698")
        add(.nano6, .red, "MC693 MC699")
        add(.nano7, .pink, "MD475 MKMV2")
        add(.nano7, .yellow, "MD476")
        add(.nano7, .blue, "MD477 MKN02")
        add(.nano7, .green, "MD478")
        add(.nano7, .purple, "MD479")
        add(.nano7, .silver, "MD480 MKN22")
        add(.nano7, .slate, "MD481")
        add(.nano7, .red, "MD744 MKN72")
        add(.nano7, .spacegray, "ME971 MKN52")
        add(.nano7, .gold, "MKMX2")
        add(.shuffle1, .white, "M9724 M9725")
        add(.shuffle2, .silver, "MA564 MB225 MB518")
        add(.shuffle2, .pink, "MA947 MB811 MB681")
        add(.shuffle2, .blue, "MA949 MB227 MB228 MB520 MB813 MB683")
        add(.shuffle2, .green, "MA951 MB229 MB522 MB815 MB685")
        add(.shuffle2, .orange, "MA953")
        add(.shuffle2, .red, "MB231 MB524 MB817 MB779")
        add(.shuffle2, .purple, "MB233 MB526")
        add(.shuffle2, .gold, "MC167")
        add(.shuffle3, .silver, "MB867 MC306")
        add(.shuffle3, .black, "MC164 MC323")
        add(.shuffle3, .green, "MC307 MC381")
        add(.shuffle3, .blue, "MC328 MC384")
        add(.shuffle3, .pink, "MC331 MC387")
        add(.shuffle3, .stainless, "MC303")
        add(.shuffle4, .silver, "MC584 MD778 MKMG2")
        add(.shuffle4, .pink, "MC585 MD773 MKM72")
        add(.shuffle4, .orange, "MC749")
        add(.shuffle4, .green, "MC750 MD776")
        add(.shuffle4, .blue, "MC751 MD775 MKME2")
        add(.shuffle4, .yellow, "MD774")
        add(.shuffle4, .purple, "MD777")
        add(.shuffle4, .slate, "MD779")
        add(.shuffle4, .red, "MD780 MKML2")
        add(.shuffle4, .spacegray, "ME949 MKMJ2")
        add(.shuffle4, .gold, "MKM92")
        return result
    }()

    static func part(_ raw: String?) -> PlayerLook? {
        guard let raw else { return nil }
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased().drop(while: { $0 == "X" })
        let token = String(value.prefix(while: { $0.isASCII && ($0.isLetter || $0.isNumber) }))
        guard token.count >= 4 else { return nil }
        if let body = cases[String(token.prefix(5))], token.dropFirst(5).allSatisfy({ $0 == "X" }) {
            return PlayerLook(body)
        }
        // SysInfo may omit the M and include a region suffix, e.g. xB029LL/A.
        let key = token.hasPrefix("M") ? token : "M" + token
        let suffix = key.dropFirst(5)
        guard suffix.count <= 3, suffix.allSatisfy(\.isLetter) else { return nil }
        return parts[String(key.prefix(5))]
    }

    // Product IDs for Apple USB mass storage, https://theapplewiki.com/wiki/USB_and_Bluetooth_PIDs
    private static let products: [UInt16: Body] = [
        0x1201: .original3, 0x1202: .original, 0x1203: .original4, 0x1204: .photo, 0x1205: .mini, 0x1209: .video,
        0x120A: .nano1, 0x1260: .nano2, 0x1261: .classic, 0x1262: .nano3, 0x1263: .nano4,
        0x1265: .nano5, 0x1266: .nano6, 0x1267: .nano7,
        0x1300: .shuffle1, 0x1301: .shuffle2, 0x1302: .shuffle3, 0x1303: .shuffle4
    ]

    static func identify(model: String?, usb: UInt16?) -> PlayerLook {
        let part = part(model)
        // A contradictory SysInfo file may be left behind when restoring another disk.
        if let usb, let hardware = products[usb], hardware != part?.body { return PlayerLook(hardware) }
        return part ?? .unknown
    }

    static let finishes: [Body: [Finish]] = Dictionary(grouping: parts.values, by: \.body)
        .mapValues { models in
            let values = Set(models.compactMap(\.finish))
            return Finish.allCases.filter { values.contains($0) }
        }
}

/// Store a manual case color locally, independent of the music database and the volume's name.
struct PlayerAppearance: Sendable {
    let automatic: PlayerLook
    let preferenceKey: String?
    var override: PlayerLook.Finish?

    var look: PlayerLook { PlayerLook(automatic.body, override ?? automatic.finish) }

    static func detect(_ device: IPodDevice) -> PlayerAppearance {
        let usb = PlayerUSB.productID(for: device.mountPoint)
        let look = PlayerLook.identify(model: device.modelNumber, usb: usb)
        let values = try? device.mountPoint.resourceValues(forKeys: [.volumeUUIDStringKey, .isVolumeKey])
        let volumeID = values?.isVolume == true ? values?.volumeUUIDString : nil
        return PlayerAppearance(look, volumeID: volumeID)
    }

    init(_ look: PlayerLook, volumeID: String?, defaults: UserDefaults = .standard) {
        automatic = look
        preferenceKey = volumeID.flatMap { id in
            id.isEmpty ? nil : "playerColor." + look.body.rawValue + "." + PodStore.digest(Data(id.utf8))
        }
        if let key = preferenceKey, let value = defaults.string(forKey: key),
           let color = PlayerLook.Finish(rawValue: value), PlayerLook.finishes[look.body]?.contains(color) == true {
            override = color
        }
    }

    mutating func setColor(_ color: PlayerLook.Finish?, defaults: UserDefaults = .standard) {
        if let color, PlayerLook.finishes[automatic.body]?.contains(color) != true { return }
        override = color
        if let key = preferenceKey { defaults.set(color?.rawValue, forKey: key) }
    }
}
