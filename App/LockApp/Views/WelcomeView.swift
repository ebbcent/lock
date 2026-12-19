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

                Button("Restaurer une sauvegarde…") { BackupActions.chooseBackupToRestore(model: model) }
                    .buttonStyle(.link)
                    .font(.callout)
                    .padding(.top, 4)
            }
        }
        .padding(48)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Emblème de l'app, repris de l'icône (bouclier et cadenas).
struct AppMark: View {
    let size: CGFloat

    var body: some View {
        Image(nsImage: NSApp.applicationIconImage)
            .resizable()
            .interpolation(.high)
            .frame(width: size * 1.25, height: size * 1.25)
            .accessibilityHidden(true)
    }
}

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

    static func chooseBackupLocation(suggestedName: String) -> URL? {
        let panel = NSSavePanel()
        panel.title = "Exporter une sauvegarde chiffrée"
        panel.message = "La sauvegarde reste chiffrée : elle s'ouvre avec le mot de passe ou la clé de récupération actuels."
        panel.prompt = "Enregistrer"
        panel.nameFieldStringValue = suggestedName
        panel.allowedContentTypes = [AppModel.backupType]
        panel.canCreateDirectories = true
        return panel.runModal() == .OK ? panel.url : nil
    }

    static func chooseBackupFile() -> URL? {
        let panel = NSOpenPanel()
        panel.title = "Restaurer une sauvegarde"
        panel.message = "Choisis un fichier de sauvegarde (.lockbackup)."
        panel.prompt = "Choisir"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [AppModel.backupType]
        return panel.runModal() == .OK ? panel.url : nil
    }

    static func chooseRestoreDestination(suggestedName: String) -> URL? {
        let panel = NSSavePanel()
        panel.title = "Emplacement du coffre restauré"
        panel.message = "Un nouveau coffre sera créé ici. Un coffre existant n'est jamais remplacé."
        panel.prompt = "Choisir"
        panel.nameFieldStringValue = suggestedName
        panel.allowedContentTypes = [AppModel.vaultType]
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, var url = panel.url else { return nil }
        if url.pathExtension != "vault" { url.appendPathExtension("vault") }
        return url
    }

    /// Emplacement synchronisé avec iCloud Drive ?
    static func isInICloudDrive(_ url: URL) -> Bool {
        let path = url.standardizedFileURL.path
        return path.contains("/Library/Mobile Documents/") || path.contains("com~apple~CloudDocs")
    }
}
