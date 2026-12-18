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
            }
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
    }

    /// Pas de restauration de fenêtre, et fenêtre exclue des captures d'écran
    /// et du partage d'écran (protection partielle, voir THREAT_MODEL.md).
    @MainActor
    static func protect(_ window: NSWindow) {
        window.isRestorable = false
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
