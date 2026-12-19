import AppKit
import SwiftUI

@main
struct LockApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var model = AppModel()

    var body: some Scene {
        Window("Lock", id: "main") {
            RootView()
                .environment(model)
                .frame(minWidth: 820, minHeight: 540)
                .onAppear {
                    appDelegate.model = model
                    #if DEBUG
                    if CommandLine.arguments.contains("-demo-screenshots") {
                        Task { await DemoScreenshots.run(model) }
                    }
                    #endif
                }
        }
        .defaultSize(width: 1080, height: 680)
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandMenu("Coffre") {
                Button("Verrouiller") { model.lock() }
                    .keyboardShortcut("l", modifiers: .command)
                    .disabled(model.screen != .main)
                Button("Vérifier l'intégrité du coffre") { Task { await model.checkIntegrity() } }
                    .disabled(model.screen != .main)
                Divider()
                Button("Exporter une sauvegarde chiffrée…") { BackupActions.exportBackup(model: model) }
                    .keyboardShortcut("e", modifiers: [.command, .shift])
                    .disabled(model.screen != .main)
                Button("Restaurer une sauvegarde…") { BackupActions.chooseBackupToRestore(model: model) }
                    .disabled(model.isBusy)
                Divider()
                Button("Nouvelle clé de récupération…") { BackupActions.confirmNewRecoveryKey(model: model) }
                    .disabled(model.screen != .main)
            }
        }

        Settings {
            SettingsView()
                .environment(model)
        }
    }
}

/// Réglages de confidentialité appliqués à toute l'application.
final class AppDelegate: NSObject, NSApplicationDelegate {
    var model: AppModel?
    private var observer: NSObjectProtocol?

    func applicationWillFinishLaunching(_ notification: Notification) {
        // macOS ne doit pas sauvegarder l'état des fenêtres sur le disque.
        UserDefaults.standard.set(false, forKey: "NSQuitAlwaysKeepsWindows")
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        observer = NotificationCenter.default.addObserver(
            forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main
        ) { notification in
            guard let window = notification.object as? NSWindow else { return }
            MainActor.assumeIsolated { Self.protect(window) }
        }
        NSApp.windows.forEach(Self.protect)
        #if DEBUG
        if CommandLine.arguments.contains("-demo-screenshots") {
            FileHandle.standardError.write(Data("[demo] lancement terminé, \(NSApp.windows.count) fenêtre(s)\n".utf8))
        }
        #endif
    }

    /// Pas de restauration de fenêtre, et fenêtre exclue des captures d'écran
    /// et du partage d'écran (protection partielle, voir THREAT_MODEL.md).
    @MainActor
    static func protect(_ window: NSWindow) {
        window.isRestorable = false
        #if DEBUG
        // Mode démonstration (données fictives) : la fenêtre doit pouvoir être
        // capturée par l'outil système.
        if CommandLine.arguments.contains("-demo-screenshots") { return }
        #endif
        window.sharingType = .none
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated {
            model?.lock()
            SecureClipboard.clearIfOwned()
        }
    }
}
