import LockCore
import SwiftUI

/// Déverrouillage par mot de passe, ou récupération par la clé.
struct UnlockView: View {
    @Environment(AppModel.self) private var model
    @State private var password = ""
    @State private var showRecovery = false
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 24) {
            AppMark(size: 72)
            VStack(spacing: 4) {
                Text(model.vaultName).font(.title.weight(.semibold))
                Text("Coffre verrouillé").foregroundStyle(.secondary)
                if let reason = model.lastAutoLockReason {
                    Label("Verrouillé automatiquement (\(reason))", systemImage: "clock.badge.checkmark")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.top, 4)
                }
            }
            HStack(spacing: 8) {
                SecureField("Mot de passe", text: $password)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 280)
                    .focused($focused)
                    .onSubmit(unlock)
                Button(action: unlock) {
                    Image(systemName: "arrow.right")
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(password.isEmpty)
            }
            HStack(spacing: 18) {
                Button("Mot de passe oublié ?") { showRecovery = true }
                    .buttonStyle(.link)
                Button("Autre coffre…") {
                    if let url = Panels.chooseVault() { model.chooseVaultToOpen(url) }
                }
                .buttonStyle(.link)
                Button("Créer un coffre…") { model.screen = .create }
                    .buttonStyle(.link)
                Button("Restaurer une sauvegarde…") { BackupActions.chooseBackupToRestore(model: model) }
                    .buttonStyle(.link)
            }
            .font(.callout)
        }
        .padding(48)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear { focused = true }
        .sheet(isPresented: $showRecovery) { RecoverySheet() }
    }

    private func unlock() {
        guard !password.isEmpty else { return }
        let typed = password
        password = ""
        Task { await model.unlock(password: typed) }
    }
}

/// Rouvre le coffre avec la clé de récupération et choisit un nouveau mot de passe.
struct RecoverySheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var key = ""
    @State private var password = ""
    @State private var confirmation = ""

    private var strength: PasswordStrength { PasswordStrength.evaluate(password) }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Récupérer l'accès").font(.title2.weight(.semibold))
            Text("Saisis ta clé de récupération (tirets et espaces facultatifs), puis choisis un nouveau mot de passe.")
                .foregroundStyle(.secondary)
            Form {
                SecureField("Clé de récupération", text: $key, prompt: Text("XXXXX-XXXXX-…"))
                    .font(.system(.body, design: .monospaced))
                SecureField("Nouveau mot de passe", text: $password, prompt: Text("Obligatoire"))
                SecureField("Confirme le mot de passe", text: $confirmation, prompt: Text("Retape-le"))
                PasswordStrengthMeter(strength: strength, isEmpty: password.isEmpty)
            }
            .formStyle(.grouped)
            HStack {
                Button("Annuler") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button("Récupérer") {
                    let typedKey = key, typedPassword = password
                    key = ""; password = ""; confirmation = ""
                    Task {
                        if await model.recover(recoveryKey: typedKey, newPassword: typedPassword) { dismiss() }
                    }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(key.isEmpty || strength < .weak || password != confirmation)
            }
        }
        .padding(24)
        .frame(width: 520)
    }
}
