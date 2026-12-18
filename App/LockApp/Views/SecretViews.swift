import LockCore
import SwiftUI

/// Affichage d'un secret : champs masqués, révélation à la demande, copie temporaire.
struct SecretDetail: View {
    @Environment(AppModel.self) private var model
    let item: VaultItem
    @State private var record: SecretRecord?
    @State private var draft: SecretRecord?
    @State private var revealed: Set<UUID> = []

    var body: some View {
        Group {
            if let draft = Binding($draft) {
                VStack(spacing: 0) {
                    ScrollView { SecretEditor(record: draft).padding(16) }
                    Divider()
                    HStack {
                        Spacer()
                        Button("Annuler") { self.draft = nil }
                            .keyboardShortcut(.cancelAction)
                        Button("Enregistrer") { save() }
                            .buttonStyle(.borderedProminent)
                            .keyboardShortcut("s", modifiers: .command)
                    }
                    .padding(10)
                }
            } else if let record {
                ScrollView {
                    VStack(spacing: 10) {
                        ForEach(record.fields) { field in
                            SecretFieldRow(field: field, isRevealed: revealed.contains(field.id)) {
                                if revealed.contains(field.id) { revealed.remove(field.id) } else { revealed.insert(field.id) }
                            } copy: {
                                model.copyToClipboard(field.value, label: field.label)
                            }
                        }
                        HStack {
                            Spacer()
                            Button("Modifier") { draft = record; revealed = [] }
                        }
                    }
                    .padding(16)
                }
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task(id: item.id) {
            do { record = try await model.readSecret(item) } catch { model.show(error) }
        }
        .onDisappear {
            // On oublie le secret affiché dès qu'on quitte la fiche.
            record = nil
            draft = nil
            revealed = []
        }
    }

    private func save() {
        guard let draft else { return }
        Task {
            if await model.replaceSecret(item, with: draft) {
                record = draft
                self.draft = nil
            }
        }
    }
}

struct SecretFieldRow: View {
    let field: SecretField
    let isRevealed: Bool
    let toggle: () -> Void
    let copy: () -> Void

    private var shownValue: String {
        if field.value.isEmpty { return "—" }
        return field.isConcealed && !isRevealed ? String(repeating: "•", count: 12) : field.value
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(field.label).font(.caption).foregroundStyle(.secondary)
                Text(shownValue)
                    .font(.system(.body, design: .monospaced))
                    .lineLimit(isRevealed || !field.isConcealed ? nil : 1)
                    .textSelection(.disabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if field.isConcealed {
                Button(action: toggle) {
                    Image(systemName: isRevealed ? "eye.slash" : "eye")
                }
                .buttonStyle(.borderless)
                .help(isRevealed ? "Masquer" : "Afficher")
            }
            Button(action: copy) {
                Image(systemName: "doc.on.doc")
            }
            .buttonStyle(.borderless)
            .disabled(field.value.isEmpty)
            .help("Copier (effacé du presse-papiers après 30 s)")
        }
        .padding(12)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

/// Édition des champs d'une fiche.
struct SecretEditor: View {
    @Binding var record: SecretRecord

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach($record.fields) { $field in
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        TextField("Nom du champ", text: $field.label)
                            .textFieldStyle(.roundedBorder)
                            .sensitiveInput()
                            .frame(maxWidth: 220)
                        Toggle("Masqué", isOn: $field.isConcealed)
                            .toggleStyle(.checkbox)
                        Spacer()
                        Button(role: .destructive) {
                            record.fields.removeAll { $0.id == field.id }
                        } label: {
                            Image(systemName: "minus.circle")
                        }
                        .buttonStyle(.borderless)
                        .help("Retirer ce champ")
                    }
                    TextField("Valeur", text: $field.value, axis: .vertical)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(.body, design: .monospaced))
                        .lineLimit(1...8)
                        .sensitiveInput()
                }
                .padding(12)
                .background(.background.secondary, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            Button {
                record.fields.append(SecretField(label: "Champ"))
            } label: {
                Label("Ajouter un champ", systemImage: "plus.circle")
            }
            .buttonStyle(.borderless)
        }
    }
}

/// Création d'un secret à partir d'un modèle.
struct NewSecretSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var tags = ""
    @State private var template: SecretRecord.Template = .login
    @State private var record = SecretRecord.Template.login.makeRecord()

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Nouveau secret").font(.title2.weight(.semibold))
            Form {
                TextField("Nom", text: $name).sensitiveInput()
                Picker("Modèle", selection: $template) {
                    ForEach(SecretRecord.Template.allCases) { Text($0.label).tag($0) }
                }
                TextField("Tags (séparés par des virgules)", text: $tags).sensitiveInput()
            }
            .formStyle(.grouped)
            .frame(height: 160)
            ScrollView { SecretEditor(record: $record) }
                .frame(minHeight: 220)
            HStack {
                Button("Annuler") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button("Ajouter au coffre") {
                    let parsedTags = tags.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
                    let current = record, currentName = name
                    Task {
                        if await model.addSecret(name: currentName, record: current, tags: parsedTags) != nil { dismiss() }
                    }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(24)
        .frame(width: 560, height: 620)
        .onChange(of: template) { record = template.makeRecord() }
    }
}

/// Création d'une note.
struct NewNoteSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var tags = ""
    @State private var text = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Nouvelle note").font(.title2.weight(.semibold))
            TextField("Titre", text: $name).textFieldStyle(.roundedBorder).sensitiveInput()
            TextField("Tags (séparés par des virgules)", text: $tags).textFieldStyle(.roundedBorder).sensitiveInput()
            TextEditor(text: $text)
                .font(.body)
                .noWritingTools()
                .frame(minHeight: 220)
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(.quaternary))
            HStack {
                Button("Annuler") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button("Ajouter au coffre") {
                    let parsedTags = tags.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
                    let currentName = name, currentText = text
                    Task {
                        if await model.addNote(name: currentName, text: currentText, tags: parsedTags) != nil { dismiss() }
                    }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(24)
        .frame(width: 560, height: 480)
    }
}

/// Changement du mot de passe maître.
struct ChangePasswordSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var current = ""
    @State private var password = ""
    @State private var confirmation = ""

    private var strength: PasswordStrength { PasswordStrength.evaluate(password) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Changer le mot de passe").font(.title2.weight(.semibold))
            Text("Aucun fichier n'est rechiffré. Ta clé de récupération reste valable.")
                .foregroundStyle(.secondary)
            Form {
                SecureField("Mot de passe actuel", text: $current, prompt: Text("Obligatoire"))
                SecureField("Nouveau mot de passe", text: $password, prompt: Text("Obligatoire"))
                SecureField("Confirme le nouveau mot de passe", text: $confirmation, prompt: Text("Retape-le"))
                PasswordStrengthMeter(strength: strength, isEmpty: password.isEmpty)
            }
            .formStyle(.grouped)
            HStack {
                Button("Annuler") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button("Changer") {
                    let old = current, new = password
                    current = ""; password = ""; confirmation = ""
                    Task { if await model.changePassword(current: old, new: new) { dismiss() } }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(current.isEmpty || strength < .weak || password != confirmation)
            }
        }
        .padding(24)
        .frame(width: 480)
    }
}
