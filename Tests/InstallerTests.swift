// Compile this test with Installer.swift, Language.swift and Sparkle, without the full app.
import Foundation
import Sparkle

@MainActor
final class PodModel {
    static let shared = PodModel()
    var hasActiveWork = false
}

@main
enum InstallerTests {
    @MainActor static func main() async throws {
        let suite = "Poddrop.UpdateTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        PoddropInstaller.migrate(defaults)
        precondition(defaults.object(forKey: "SUEnableAutomaticChecks") == nil)
        defaults.set(false, forKey: "checkForUpdatesAtLaunch")
        PoddropInstaller.migrate(defaults)
        precondition(defaults.object(forKey: "SUEnableAutomaticChecks") as? Bool == false)
        defaults.set(true, forKey: "SUEnableAutomaticChecks")
        PoddropInstaller.migrate(defaults)
        precondition(defaults.bool(forKey: "SUEnableAutomaticChecks"))

        let installer = PoddropInstaller.shared
        let selector = NSSelectorFromString("updater:shouldPostponeRelaunchForUpdate:untilInvokingBlock:")
        precondition(installer.responds(to: selector))
        var resumes = 0
        precondition(!installer.postponeIfBusy { resumes += 1 })
        PodModel.shared.hasActiveWork = true
        precondition(installer.postponeIfBusy { resumes += 1 })
        try await Task.sleep(for: .milliseconds(650))
        precondition(resumes == 0)
        PodModel.shared.hasActiveWork = false
        for _ in 0..<40 where resumes == 0 { try await Task.sleep(for: .milliseconds(50)) }
        precondition(resumes == 1)
        print("PASS Sparkle delegate, update preferences migration, safe deferral and single resume")
    }
}
