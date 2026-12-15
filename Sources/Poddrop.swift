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
    var body: some Scene {
        Window("Poddrop", id: "main") {
            ContentView(model: model)
                .id(model.language)
                .environment(\.locale, model.language.locale)
                .onAppear { model.start() }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                    model.checkUSB()
                    if model.library != nil && !model.browsingTouch && model.busy == nil && !model.demo,
                       let path = model.library?.device.iTunesDBURL.path, !FileManager.default.fileExists(atPath: path) {
                        model.disconnect()
                    }
                }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 960, height: 620)
        .commands {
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
