import LockCore
import SwiftUI

/// Création d'un coffre : emplacement, mot de passe deux fois, solidité.
struct CreateVaultView: View {
    @Environment(AppModel.self) private var model
    @State private var location: URL?
    @State private var password = ""
    @State private var confirmation = ""

    private var strength: PasswordStrength { PasswordStrength.evaluate(password) }
    private var canCreate: Bool {
        location != nil && strength >= .weak && password == confirmation
    }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    LabeledContent("Emplacement") {
                        HStack {
                            Text(location?.lastPathComponent ?? "Aucun")
                                .foregroundStyle(location == nil ? .secondary : .primary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Button("Choisir…") { location = Panels.chooseNewVaultLocation() }
                        }
                    }
                    if let location, Panels.isInICloudDrive(location) {
                        Label("Cet emplacement est synchronisé avec iCloud Drive. Seuls des fichiers chiffrés y partiraient, mais tu as choisi de n'utiliser aucun cloud.",
                              systemImage: "icloud.and.arrow.up")
                            .foregroundStyle(.orange)
                            .font(.callout)
                    }
                } header: {
                    Text("Nouveau coffre")
                }

                Section {
                    SecureField("Mot de passe maître", text: $password, prompt: Text("Obligatoire"))
                        .textContentType(.newPassword)
                    SecureField("Confirme le mot de passe", text: $confirmation, prompt: Text("Retape-le"))
                        .textContentType(.newPassword)
                    PasswordStrengthMeter(strength: strength, isEmpty: password.isEmpty)
                    if !confirmation.isEmpty && password != confirmation {
                        Label("Les deux saisies ne correspondent pas.", systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.red)
                            .font(.callout)
                    }
                } header: {
                    Text("Mot de passe maître")
                } footer: {
                    Text("Une phrase de plusieurs mots est à la fois solide et facile à retenir. Sans ce mot de passe ni la clé de récupération, le coffre est définitivement inaccessible.")
                        .foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
            .frame(maxWidth: 560)

            HStack {
                Button("Annuler") {
                    password = ""; confirmation = ""
                    model.screen = model.vaultURL == nil ? .welcome : .unlock
                }
                .keyboardShortcut(.cancelAction)
                Spacer()
                Button("Créer le coffre") {
                    guard let location else { return }
                    let typed = password
                    password = ""; confirmation = ""
                    Task { await model.createVault(at: location, password: typed) }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(!canCreate)
            }
            .frame(maxWidth: 520)
            .padding(.bottom, 28)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct PasswordStrengthMeter: View {
    let strength: PasswordStrength
    let isEmpty: Bool

    private var color: Color {
        switch strength {
        case .tooShort: return .red
        case .weak: return .orange
        case .fair: return .yellow
        case .strong: return .green
        }
    }

    var body: some View {
        HStack(spacing: 10) {
            HStack(spacing: 4) {
                ForEach(0..<4) { index in
                    Capsule()
                        .fill(!isEmpty && index <= strength.rawValue ? color : Color.secondary.opacity(0.2))
                        .frame(width: 34, height: 6)
                }
            }
            Text(isEmpty ? "Solidité" : strength.label)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }
}
