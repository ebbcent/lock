import AppKit
import Foundation

/// Verrouillage automatique du coffre.
///
/// Déclencheurs :
/// - inactivité dans l'app (aucune frappe, aucun clic, aucun défilement)
///   pendant le délai choisi dans les Réglages (5 minutes par défaut) ;
/// - mise en veille du Mac ou de l'écran ;
/// - verrouillage de la session, économiseur d'écran ;
/// - changement d'utilisateur (la session passe à l'arrière-plan).
///
/// Les notifications `com.apple.screenIsLocked` et
/// `com.apple.screensaver.didstart` ne sont pas documentées par Apple ; la
/// mise en veille et le changement d'utilisateur, eux, le sont.
@MainActor
final class AutoLock {
    enum Reason: String {
        case inactivity = "inactivité"
        case sleep = "mise en veille"
        case screenLocked = "verrouillage de la session"
        case screenSaver = "économiseur d'écran"
        case sessionSwitched = "changement d'utilisateur"
    }

    /// Clé des Réglages (une durée, aucune donnée sensible).
    static let delayKey = "delaiVerrouillageMinutes"
    static let defaultDelayMinutes = 5
    static let delayChoices = [1, 2, 5, 10, 15, 30, 60]
    static let checkInterval: TimeInterval = 5

    /// Délai imposé en mode démonstration, pour le tester rapidement.
    var overrideDelay: TimeInterval?
    /// Pendant l'affichage de la clé de récupération, l'inactivité ne verrouille pas
    /// (on la recopie à la main). Les autres déclencheurs restent actifs.
    var pausesInactivity: () -> Bool = { false }

    private let onLock: (Reason) -> Void
    private var lastActivity = Date()
    private var monitor: Any?
    private var timer: Timer?
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []

    init(onLock: @escaping (Reason) -> Void) {
        self.onLock = onLock
    }

    var delay: TimeInterval {
        if let overrideDelay { return overrideDelay }
        let minutes = UserDefaults.standard.object(forKey: Self.delayKey) as? Int ?? Self.defaultDelayMinutes
        return TimeInterval(max(1, minutes) * 60)
    }

    func start() {
        guard timer == nil else { return }
        lastActivity = Date()
        monitor = NSEvent.addLocalMonitorForEvents(
            matching: [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel, .flagsChanged]
        ) { [weak self] event in
            MainActor.assumeIsolated { self?.noteActivity() }
            return event
        }
        let timer = Timer(timeInterval: Self.checkInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkInactivity() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer

        let workspace = NSWorkspace.shared.notificationCenter
        observe(workspace, NSWorkspace.willSleepNotification, .sleep)
        observe(workspace, NSWorkspace.screensDidSleepNotification, .sleep)
        observe(workspace, NSWorkspace.sessionDidResignActiveNotification, .sessionSwitched)
        let distributed = DistributedNotificationCenter.default()
        observe(distributed, Notification.Name("com.apple.screenIsLocked"), .screenLocked)
        observe(distributed, Notification.Name("com.apple.screensaver.didstart"), .screenSaver)
    }

    /// Repart de zéro (après un déverrouillage, par exemple).
    func noteActivity() {
        lastActivity = Date()
    }

    func checkInactivity() {
        if pausesInactivity() {
            lastActivity = Date()
            return
        }
        if Date().timeIntervalSince(lastActivity) >= delay {
            lastActivity = Date()
            onLock(.inactivity)
        }
    }

    private func observe(_ center: NotificationCenter, _ name: Notification.Name, _ reason: Reason) {
        let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.onLock(reason) }
        }
        observers.append((center, token))
    }
}
