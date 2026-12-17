import SwiftUI
import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if PodModel.shared.hasActiveWork {
            NSApp.activate(ignoringOtherApps: true)
            NSApp.windows.first?.makeKeyAndOrderFront(nil)
            NSSound.beep()
            return .terminateCancel
        }
        return .terminateNow
    }
    func applicationWillTerminate(_ notification: Notification) { PodModel.shared.clearDemo() }
}

@main
struct Poddrop: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject private var model = PodModel.shared
    @StateObject private var updates = PoddropUpdates()
    #if PODDROP_SPARKLE
    @ObservedObject private var installer = PoddropInstaller.shared
    #else
    @AppStorage(PodSettings.autoCheckKey) private var checkAtLaunch = true
    #endif
    var body: some Scene {
        Window("Poddrop", id: "main") {
            VStack(spacing: 0) {
                ContentView(model: model)
                if let notice = updates.notice {
                    UpdateBanner(notice: notice, installed: updates.installed?.text ?? "", dismiss: updates.dismiss)
                }
            }
            .id(model.language)
            .environment(\.locale, model.language.locale)
            .onAppear {
                model.start()
                #if PODDROP_SPARKLE
                updates.start(automatic: false)
                installer.start()
                #else
                updates.start(automatic: checkAtLaunch)
                #endif
            }
            #if !PODDROP_SPARKLE
            .onChange(of: checkAtLaunch) { if !checkAtLaunch { updates.stopAutomaticCheck() } }
            #endif
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                model.checkUSB()
                if model.library != nil && !model.browsingTouch && model.busy == nil && !model.demo,
                   let device = model.library?.device, !PodStore(device).hasMusicIndex {
                    model.disconnect()
                }
            }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 960, height: 620)
        .commands {
            CommandGroup(after: .appInfo) {
                Button("Last.fm") { model.section = .lastFM }
                    .disabled(model.busy != nil || model.showSettings || model.confirmation != nil)
                #if PODDROP_SPARKLE
                Button(tr("Проверить обновления…", "Check for Updates…")) { installer.check() }
                    .disabled(!installer.canCheck || model.hasActiveWork)
                #else
                Button(tr("Проверить обновления…", "Check for Updates…")) { updates.check() }
                    .disabled(updates.notice == .checking)
                #endif
            }
            CommandGroup(replacing: .appSettings) {
                Button(tr("Настройки…", "Settings…")) { model.showSettings = true }.keyboardShortcut(",")
                    .disabled(model.busy != nil || model.confirmation != nil)
            }
            CommandGroup(replacing: .newItem) {
                Button(tr("Открыть диск iPod…", "Open iPod Disk…")) { model.selectDevice() }.keyboardShortcut("o").disabled(model.busy != nil)
                Button(tr("Добавить музыку…", "Add Music…")) { model.pickTracks() }.keyboardShortcut("i").disabled(!model.canEdit)
                Button(tr("Обновить", "Refresh")) { model.refresh() }.keyboardShortcut("r").disabled(model.busy != nil)
                Button(model.mounted ? tr("Извлечь iPod", "Eject iPod") : tr("Закрыть медиатеку", "Close Library")) { model.eject() }.keyboardShortcut("e")
                    .disabled(model.library == nil || model.busy != nil)
            }
            CommandGroup(replacing: .undoRedo) {
                Button(tr("Отменить изменение медиатеки", "Undo Library Change")) { model.perform(.undo) }.keyboardShortcut("z").disabled(!model.canUndo)
            }
            CommandGroup(replacing: .help) {
                Button(tr("Как пользоваться Poddrop", "Poddrop Help")) { model.showInfo = true }.keyboardShortcut("?", modifiers: .command)
            }
        }
    }
}
