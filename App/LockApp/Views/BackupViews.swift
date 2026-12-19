import AppKit
import LockCore
import SwiftUI

/// Actions du menu Coffre liées à la sauvegarde et à la clé de récupération.
@MainActor
enum BackupActions {
    static func exportBackup(model: AppModel) {
        let date = Date().formatted(.iso8601.year().month().day())
        guard let url = Panels.chooseBackupLocation(suggestedName: "\(model.vaultName) \(date).\(VaultBackup.fileExtension)") else { return }
        Task { await model.exportBackup(to: url) }
    }

    static func chooseBackupToRestore(model: AppModel) {
        guard let url = Panels.chooseBackupFile() else { return }
        model.backupToRestore = url
    }

    static func confirmNewRecoveryKey(model: AppModel) {
        let alert = NSAlert()
        alert.messageText = "Générer une nouvelle clé de récupération ?"
        alert.informativeText = """
        L'ancienne clé ne permettra plus d'ouvrir ce coffre. La nouvelle s'affichera une seule fois : prépare de quoi la noter.

        Attention : une sauvegarde faite avant ce changement s'ouvre toujours avec l'ancienne clé (et l'ancien mot de passe). Fais une nouvelle sauvegarde ensuite.
        """
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Générer")
        alert.addButton(withTitle: "Annuler")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        Task { await model.regenerateRecoveryKey() }
    }
}

/// Restauration d'une sauvegarde : emplacement du nouveau coffre, puis mot de
/// passe ou clé de récupération en vigueur au moment de la sauvegarde.
struct RestoreSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let backupURL: URL
    @State private var destination: URL?
    @State private var useRecoveryKey = false
    @State private var secret = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label("Restaurer une sauvegarde", systemImage: "clock.arrow.circlepath")
                .font(.title2.weight(.semibold))
            Form {
                LabeledContent("Sauvegarde", value: backupURL.lastPathComponent)
                LabeledContent("Nouveau coffre") {
                    HStack {
                        Text(destination?.lastPathComponent ?? "Aucun").foregroundStyle(.secondary)
                        Button("Choisir…") {
                            let name = backupURL.deletingPathExtension().lastPathComponent + " (restauré).vault"
                            destination = Panels.chooseRestoreDestination(suggestedName: name)
                        }
                    }
                }
                Picker("Déverrouiller avec", selection: $useRecoveryKey) {
                    Text("Mot de passe").tag(false)
                    Text("Clé de récupération").tag(true)
                }
                .pickerStyle(.segmented)
                SecureField(useRecoveryKey ? "Clé de récupération" : "Mot de passe", text: $secret,
                            prompt: Text(useRecoveryKey ? "XXXXX-XXXXX-…" : "Celui de la sauvegarde"))
                    .sensitiveInput()
            }
            .formStyle(.grouped)
            Text("Utilise le mot de passe ou la clé de récupération valables au moment de la sauvegarde. Le coffre restauré est entièrement vérifié avant d'être proposé à l'ouverture.")
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack {
                Button("Annuler", role: .cancel) { close() }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button("Restaurer") { restore() }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(destination == nil || secret.isEmpty)
            }
        }
        .padding(24)
        .frame(width: 520)
    }

    private func restore() {
        guard let destination else { return }
        let typed = secret
        secret = ""
        Task {
            if await model.restoreBackup(from: backupURL, to: destination, secret: typed, useRecoveryKey: useRecoveryKey) {
                close()
            }
        }
    }

    private func close() {
        secret = ""
        model.backupToRestore = nil
        dismiss()
    }
}
