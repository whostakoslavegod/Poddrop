#if PODDROP_SPARKLE
import SwiftUI
import Combine
import Sparkle

/// Sparkle owns its preferences and schedule. Only one updater is allowed per app,
/// even if the user changes language or reopens the settings sheet.
@MainActor
final class PoddropInstaller: NSObject, ObservableObject, SPUUpdaterDelegate {
    static let shared = PoddropInstaller { PodModel.shared.hasActiveWork }
    private let busy: () -> Bool
    private lazy var controller = SPUStandardUpdaterController(
        startingUpdater: false, updaterDelegate: self, userDriverDelegate: nil)
    private var started = false
    @Published private(set) var canCheck = false
    @Published private(set) var checks = false
    @Published private(set) var downloads = false

    init(busy: @escaping () -> Bool) {
        self.busy = busy
        super.init()
    }

    static func migrate(_ defaults: UserDefaults) {
        if defaults.object(forKey: "SUEnableAutomaticChecks") == nil,
           let previous = defaults.object(forKey: "checkForUpdatesAtLaunch") as? Bool {
            defaults.set(previous, forKey: "SUEnableAutomaticChecks")
        }
    }

    func start() {
        guard !started else { return }
        started = true
        Self.migrate(.standard)
        controller.startUpdater()
        let updater = controller.updater
        updater.publisher(for: \.canCheckForUpdates).assign(to: &$canCheck)
        updater.publisher(for: \.automaticallyChecksForUpdates).assign(to: &$checks)
        updater.publisher(for: \.automaticallyDownloadsUpdates).assign(to: &$downloads)
        if updater.automaticallyChecksForUpdates { updater.checkForUpdatesInBackground() }
    }

    func setChecks(_ enabled: Bool) {
        let updater = controller.updater
        if !enabled && updater.automaticallyDownloadsUpdates { updater.automaticallyDownloadsUpdates = false }
        updater.automaticallyChecksForUpdates = enabled
    }

    func setDownloads(_ enabled: Bool) {
        guard !enabled || checks else { return }
        controller.updater.automaticallyDownloadsUpdates = enabled
    }

    func check() {
        guard canCheck, !busy() else { return }
        controller.checkForUpdates(nil)
    }

    func updater(_ updater: SPUUpdater, shouldPostponeRelaunchForUpdate item: SUAppcastItem,
                 untilInvokingBlock installHandler: @escaping () -> Void) -> Bool {
        postponeIfBusy(installHandler)
    }

    // Only wait while an installation is actually pending. The app delegate
    // also blocks a quit that races the next device operation.
    func postponeIfBusy(_ resume: @escaping () -> Void) -> Bool {
        guard busy() else { return false }
        Task { @MainActor in
            while busy() {
                do { try await Task.sleep(for: .milliseconds(500)) }
                catch { return }
            }
            resume()
        }
        return true
    }
}

struct UpdatePreferences: View {
    @ObservedObject private var installer = PoddropInstaller.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Toggle(isOn: Binding(get: { installer.checks }, set: installer.setChecks)) {
                Text(tr("Проверять обновления автоматически", "Automatically check for updates"))
                    .frame(maxWidth: .infinity, alignment: .leading)
            }.toggleStyle(.switch).font(.headline)
            Toggle(tr("Устанавливать обновления при выходе из Poddrop", "Install updates when I quit Poddrop"),
                   isOn: Binding(get: { installer.downloads }, set: installer.setDownloads))
                .toggleStyle(.checkbox).disabled(!installer.checks)
                .help(tr("Poddrop загрузит обновление в фоне и дождётся завершения работы с iPod.",
                         "Poddrop downloads updates in the background and waits for iPod operations to finish."))
        }
    }
}
#endif
