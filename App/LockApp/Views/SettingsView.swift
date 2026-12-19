import SwiftUI

/// Réglages (⌘,) : délai du verrouillage automatique et rappel des protections.
struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @AppStorage(AutoLock.delayKey) private var delayMinutes = AutoLock.defaultDelayMinutes

    var body: some View {
        Form {
            Section("Verrouillage automatique") {
                Picker("Verrouiller après", selection: $delayMinutes) {
                    ForEach(AutoLock.delayChoices, id: \.self) { minutes in
                        Text(minutes == 1 ? "1 minute d'inactivité" : minutes == 60 ? "1 heure d'inactivité" : "\(minutes) minutes d'inactivité")
                            .tag(minutes)
                    }
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("Le coffre se verrouille aussi toujours :")
                    Text("• à la mise en veille du Mac ou de l'écran ;")
                    Text("• au verrouillage de la session et à l'économiseur d'écran ;")
                    Text("• au changement d'utilisateur et à la fermeture de la fenêtre.")
                }
                .font(.callout)
                .foregroundStyle(.secondary)
            }
            Section("Presse-papiers") {
                Text("Un secret copié est effacé au bout de \(Int(SecureClipboard.clearDelay)) secondes et au verrouillage. Il n'est jamais envoyé à tes autres appareils.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Section("Coffre ouvert") {
                if let summary = model.kdfSummary {
                    LabeledContent("Protection du mot de passe", value: "Argon2id, \(summary)")
                } else {
                    Text("Aucun coffre ouvert.").foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 480)
        .fixedSize(horizontal: false, vertical: true)
    }
}
