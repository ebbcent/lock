import AppKit

/// Presse-papiers pour les secrets (règle 6).
///
/// - Copie limitée à ce Mac : pas de presse-papiers universel (Handoff).
/// - Marquée « confidentielle » et « transitoire » selon la convention
///   nspasteboard.org, que respectent les gestionnaires de presse-papiers.
/// - Effacée au bout de 30 secondes, au verrouillage et à la fermeture de l'app,
///   mais seulement si elle n'a pas été remplacée entre-temps par autre chose.
@MainActor
enum SecureClipboard {
    static let clearDelay: TimeInterval = 30
    private static var ownedChangeCount: Int?
    private static var clearTask: Task<Void, Never>?

    private static let concealedType = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")
    private static let transientType = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")

    static func copy(_ value: String) {
        let pasteboard = NSPasteboard.general
        _ = pasteboard.prepareForNewContents(with: .currentHostOnly)
        pasteboard.setString(value, forType: .string)
        pasteboard.setData(Data(), forType: concealedType)
        pasteboard.setData(Data(), forType: transientType)
        ownedChangeCount = pasteboard.changeCount

        clearTask?.cancel()
        clearTask = Task {
            try? await Task.sleep(for: .seconds(clearDelay))
            if !Task.isCancelled { clearIfOwned() }
        }
    }

    static func clearIfOwned() {
        clearTask?.cancel()
        clearTask = nil
        guard let owned = ownedChangeCount else { return }
        if NSPasteboard.general.changeCount == owned {
            NSPasteboard.general.clearContents()
        }
        ownedChangeCount = nil
    }
}
