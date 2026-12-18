import AppKit
import SwiftUI

/// Écran d'accueil : ouvrir ou créer un coffre.
struct WelcomeView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 28) {
            AppMark(size: 84)
            VStack(spacing: 6) {
                Text("Lock").font(.largeTitle.weight(.semibold))
                Text("Tes documents, secrets et notes, chiffrés sur ce Mac.\nAucun compte, aucun cloud, aucune connexion.")
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
            }
            VStack(spacing: 10) {
                Button {
                    if let url = Panels.chooseVault() { model.chooseVaultToOpen(url) }
                } label: {
                    Label("Ouvrir un coffre…", systemImage: "lock.open")
                        .frame(width: 240)
                }
                .controlSize(.large)
                .buttonStyle(.borderedProminent)
                .keyboardShortcut("o", modifiers: .command)

                Button {
                    model.screen = .create
                } label: {
                    Label("Créer un coffre…", systemImage: "plus")
                        .frame(width: 240)
                }
                .controlSize(.large)
                .keyboardShortcut("n", modifiers: .command)
            }
        }
        .padding(48)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Emblème de l'app (symbole système en attendant l'icône de l'étape 4).
struct AppMark: View {
    let size: CGFloat

    var body: some View {
        Image(systemName: "lock.shield.fill")
            .font(.system(size: size * 0.6, weight: .medium))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(
                LinearGradient(colors: [Color.accentColor, Color.accentColor.opacity(0.7)],
                               startPoint: .topLeading, endPoint: .bottomTrailing),
                in: RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
            )
            .shadow(color: .black.opacity(0.15), radius: 10, y: 4)
    }
}

/// Fenêtres système Ouvrir / Enregistrer. Dans le bac à sable, ce sont elles
/// qui donnent à l'app le droit d'accéder à l'emplacement choisi.
@MainActor
enum Panels {
    static func chooseVault() -> URL? {
        let panel = NSOpenPanel()
        panel.title = "Ouvrir un coffre"
        panel.message = "Choisis un coffre (.vault)."
        panel.prompt = "Ouvrir"
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.treatsFilePackagesAsDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [AppModel.vaultType, .folder]
        return panel.runModal() == .OK ? panel.url : nil
    }

    static func chooseNewVaultLocation() -> URL? {
        let panel = NSSavePanel()
        panel.title = "Créer un coffre"
        panel.message = "Choisis où enregistrer le coffre. Évite iCloud Drive si tu ne veux aucun cloud."
        panel.prompt = "Choisir"
        panel.nameFieldStringValue = "Mon coffre.vault"
        panel.allowedContentTypes = [AppModel.vaultType]
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, var url = panel.url else { return nil }
        if url.pathExtension != "vault" { url.appendPathExtension("vault") }
        return url
    }

    static func chooseDocuments() -> [URL] {
        let panel = NSOpenPanel()
        panel.title = "Ajouter des documents"
        panel.prompt = "Ajouter"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        return panel.runModal() == .OK ? panel.urls : []
    }

    static func chooseExportLocation(suggestedName: String) -> URL? {
        let panel = NSSavePanel()
        panel.title = "Exporter en clair"
        panel.message = "Le fichier exporté ne sera plus chiffré."
        panel.prompt = "Exporter"
        panel.nameFieldStringValue = suggestedName
        panel.canCreateDirectories = true
        return panel.runModal() == .OK ? panel.url : nil
    }

    /// Emplacement synchronisé avec iCloud Drive ?
    static func isInICloudDrive(_ url: URL) -> Bool {
        let path = url.standardizedFileURL.path
        return path.contains("/Library/Mobile Documents/") || path.contains("com~apple~CloudDocs")
    }
}
