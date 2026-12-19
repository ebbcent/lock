import AppKit
import SwiftUI

/// Clé de récupération, affichée une seule fois après la création du coffre.
struct RecoveryKeyView: View {
    @Environment(AppModel.self) private var model
    @State private var hasWrittenItDown = false

    private var groups: [String] {
        (model.recoveryKeyText ?? "").split(separator: "-").map(String.init)
    }

    var body: some View {
        VStack(spacing: 22) {
            Image(systemName: "key.horizontal.fill")
                .font(.system(size: 40))
                .foregroundStyle(.orange)
            VStack(spacing: 6) {
                Text("Clé de récupération").font(.title.weight(.semibold))
                Text(model.recoveryKeyIsReplacement
                     ? "Nouvelle clé : l'ancienne ne fonctionne plus. Elle n'apparaîtra qu'une seule fois."
                     : "Elle n'apparaîtra qu'une seule fois.")
                    .foregroundStyle(.secondary)
            }

            RecoveryKeyGrid(groups: groups)

            VStack(alignment: .leading, spacing: 8) {
                Label("Recopie-la sur papier et range-la hors de ton Mac.", systemImage: "pencil.and.list.clipboard")
                Label("Elle seule permet de rouvrir le coffre si tu oublies ton mot de passe.", systemImage: "lifepreserver")
                Label("Sans elle, un mot de passe perdu = données perdues, définitivement : personne ne peut les récupérer.",
                      systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
            }
            .font(.callout)
            .frame(maxWidth: 520, alignment: .leading)

            HStack(spacing: 16) {
                Button {
                    RecoveryKeyPrinter.print(groups: groups)
                } label: {
                    Label("Imprimer…", systemImage: "printer")
                }
                .help("Le système d'impression peut garder une copie temporaire du document sur le disque. Recopier à la main reste le plus sûr.")
                Text("L'impression peut laisser une copie temporaire sur le disque.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Divider().frame(maxWidth: 520)

            Toggle("J'ai noté ma clé de récupération et je la garde en lieu sûr", isOn: $hasWrittenItDown)
                .toggleStyle(.checkbox)
            Button("Continuer") { model.finishRecoveryKey() }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .keyboardShortcut(.defaultAction)
                .disabled(!hasWrittenItDown)
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct RecoveryKeyGrid: View {
    let groups: [String]

    var body: some View {
        let columns = Array(repeating: GridItem(.fixed(86), spacing: 10), count: 4)
        LazyVGrid(columns: columns, spacing: 10) {
            ForEach(Array(groups.enumerated()), id: \.offset) { _, group in
                Text(group)
                    .font(.system(.title3, design: .monospaced).weight(.medium))
                    .padding(.vertical, 6)
                    .frame(maxWidth: .infinity)
                    .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
        }
        .frame(width: 4 * 86 + 3 * 10)
        .padding(18)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .textSelection(.disabled)
    }
}

@MainActor
enum RecoveryKeyPrinter {
    static func print(groups: [String]) {
        let content = VStack(alignment: .leading, spacing: 16) {
            Text("Lock : clé de récupération").font(.title2.bold())
            Text(groups.joined(separator: "-")).font(.system(size: 15, design: .monospaced))
            Text("À conserver en lieu sûr, hors de l'ordinateur. Elle permet de rouvrir le coffre si le mot de passe est oublié.")
        }
        .padding(40)
        .frame(width: 540, alignment: .leading)
        .foregroundStyle(.black)
        .background(.white)

        let view = NSHostingView(rootView: content)
        view.frame = NSRect(x: 0, y: 0, width: 540, height: 260)
        let operation = NSPrintOperation(view: view)
        operation.showsPrintPanel = true
        operation.run()
    }
}
