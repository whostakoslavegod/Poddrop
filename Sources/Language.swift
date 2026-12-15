import Foundation

enum AppLanguage: String, CaseIterable {
    case system, ru, en

    static var current: AppLanguage {
        get { AppLanguage(rawValue: UserDefaults.standard.string(forKey: "appLanguage") ?? "") ?? .system }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "appLanguage") }
    }

    private static let russianSystem = Locale.preferredLanguages.first?.hasPrefix("ru") == true
    var russian: Bool { self == .ru || (self == .system && Self.russianSystem) }
    var locale: Locale { Locale(identifier: russian ? "ru_RU" : "en_US") }
    var name: String {
        switch self {
        case .system: tr("Как в macOS", "System default")
        case .en: "English"
        case .ru: "Русский"
        }
    }
}

/// Use the same language for SwiftUI, AppKit panels and background reports.
/// Only the selected interpolation runs, including for large selections.
func tr(_ ru: @autoclosure () -> String, _ en: @autoclosure () -> String) -> String {
    AppLanguage.current.russian ? ru() : en()
}
