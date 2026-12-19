// Envoie une notification distribuée, comme le fait macOS quand la session
// se verrouille. Sert uniquement aux tests de la CI (mode démonstration).
// Utilisation : swift App/Scripts/post-notification.swift com.apple.screenIsLocked
import Foundation

let name = CommandLine.arguments.dropFirst().first ?? "com.apple.screenIsLocked"
DistributedNotificationCenter.default().postNotificationName(
    Notification.Name(name), object: nil, userInfo: nil, deliverImmediately: true
)
// Laisse le temps à la notification de partir.
RunLoop.current.run(until: Date().addingTimeInterval(0.5))
print("Notification envoyée : \(name)")
