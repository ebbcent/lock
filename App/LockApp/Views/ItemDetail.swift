import AppKit
import LockCore
import PDFKit
import SwiftUI
import UniformTypeIdentifiers

/// Panneau de détail : en-tête commun, puis contenu selon le type.
struct ItemDetail: View {
    @Environment(AppModel.self) private var model
    let item: VaultItem
    @Binding var itemToDelete: VaultItem?

    var body: some View {
        VStack(spacing: 0) {
            ItemHeader(item: item, itemToDelete: $itemToDelete)
            Divider()
            switch item.kind {
            case .document: DocumentPreview(item: item)
            case .secret: SecretDetail(item: item)
            case .note: NoteEditor(item: item)
            }
        }
    }
}

// MARK: - En-tête (nom, tags, informations)

struct ItemHeader: View {
    @Environment(AppModel.self) private var model
    let item: VaultItem
    @Binding var itemToDelete: VaultItem?
    @State private var name = ""
    @State private var tags = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: ItemStyle.icon(for: item))
                    .font(.title2)
                    .foregroundStyle(ItemStyle.color(for: item.kind))
                TextField("Nom", text: $name)
                    .textFieldStyle(.plain)
                    .font(.title2.weight(.semibold))
                    .sensitiveInput()
                    .onSubmit(save)
                Spacer()
                if item.kind != .secret {
                    Button {
                        ItemActions.export(item, model: model)
                    } label: {
                        Label("Exporter", systemImage: "square.and.arrow.up")
                    }
                    .labelStyle(.iconOnly)
                    .help("Exporter en clair vers un fichier")
                }
                Button(role: .destructive) {
                    itemToDelete = item
                } label: {
                    Label("Supprimer", systemImage: "trash")
                }
                .labelStyle(.iconOnly)
                .help("Supprimer du coffre")
            }
            .controlSize(.large)
            HStack(spacing: 6) {
                Image(systemName: "number").foregroundStyle(.secondary)
                TextField("Tags, séparés par des virgules", text: $tags)
                    .textFieldStyle(.plain)
                    .sensitiveInput()
                    .onSubmit(save)
            }
            .font(.callout)
            Text("\(item.kind.label) · \(Formatting.size(item.size)) · ajouté le \(item.created.formatted(date: .abbreviated, time: .shortened)) · modifié le \(item.modified.formatted(date: .abbreviated, time: .shortened))")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(16)
        .onAppear(perform: reset)
        .onChange(of: item) { reset() }
    }

    private var parsedTags: [String] {
        tags.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    private func reset() {
        name = item.name
        tags = item.tags.joined(separator: ", ")
    }

    private func save() {
        guard name != item.name || parsedTags != item.tags else { return }
        Task { await model.updateMetadata(item, name: name, tags: parsedTags) }
    }
}

// MARK: - Documents : aperçu en mémoire uniquement

enum DocumentKind {
    case image, pdf, text, other

    init(filename: String?) {
        guard let ext = filename.map({ ($0 as NSString).pathExtension }), !ext.isEmpty,
              let type = UTType(filenameExtension: ext) else { self = .other; return }
        if type.conforms(to: .pdf) { self = .pdf }
        else if type.conforms(to: .image) { self = .image }
        else if type.conforms(to: .text) || type.conforms(to: .sourceCode) { self = .text }
        else { self = .other }
    }
}

/// Aperçu construit en mémoire à partir du contenu déchiffré : aucun fichier
/// temporaire, pas de Quick Look, pas de miniature.
struct DocumentPreview: View {
    @Environment(AppModel.self) private var model
    let item: VaultItem
    @State private var content: Preview = .loading

    enum Preview {
        case loading, image(NSImage), pdf(PDFDocument), text(String), unavailable(String)
    }

    static let maxPreviewSize: Int64 = 50 * 1024 * 1024

    var body: some View {
        Group {
            switch content {
            case .loading:
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            case .image(let image):
                Image(nsImage: image)
                    .resizable()
                    .scaledToFit()
                    .padding(20)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .pdf(let document):
                PDFPreview(document: document)
            case .text(let text):
                ScrollView {
                    Text(text)
                        .font(.system(.body, design: .monospaced))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(16)
                }
            case .unavailable(let reason):
                ContentUnavailableView {
                    Label("Pas d'aperçu", systemImage: "eye.slash")
                } description: {
                    Text(reason)
                } actions: {
                    Button("Exporter en clair…") { ItemActions.export(item, model: model) }
                }
            }
        }
        .task(id: item.id) { await load() }
    }

    private func load() async {
        let kind = DocumentKind(filename: item.originalFilename)
        guard kind != .other else {
            content = .unavailable("Aperçu impossible pour ce type de fichier. Exporte-le pour l'ouvrir dans une autre app.")
            return
        }
        guard item.size <= Self.maxPreviewSize else {
            content = .unavailable("Fichier trop volumineux pour l'aperçu.")
            return
        }
        do {
            let bytes = try await model.readContent(of: item, maxSize: Self.maxPreviewSize)
            // Copie nécessaire pour les frameworks d'affichage (non effaçable).
            let data = bytes.withUnsafeBytes { Data($0) }
            bytes.wipe()
            switch kind {
            case .image:
                content = NSImage(data: data).map(Preview.image) ?? .unavailable("Image illisible.")
            case .pdf:
                content = PDFDocument(data: data).map(Preview.pdf) ?? .unavailable("PDF illisible.")
            case .text:
                content = .text(String(decoding: data, as: UTF8.self))
            case .other:
                break
            }
        } catch {
            content = .unavailable((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
        }
    }
}

struct PDFPreview: NSViewRepresentable {
    let document: PDFDocument

    func makeNSView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        view.document = document
        return view
    }

    func updateNSView(_ view: PDFView, context: Context) {
        if view.document !== document { view.document = document }
    }
}

// MARK: - Notes

struct NoteEditor: View {
    @Environment(AppModel.self) private var model
    let item: VaultItem
    @State private var text = ""
    @State private var savedText = ""
    @State private var loaded = false

    var body: some View {
        VStack(spacing: 0) {
            if loaded {
                TextEditor(text: $text)
                    .font(.body)
                    .scrollContentBackground(.hidden)
                    .padding(12)
                    .noWritingTools()
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            Divider()
            HStack {
                Text(text == savedText ? "Enregistré" : "Modifications non enregistrées")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Annuler les modifications") { text = savedText }
                    .disabled(text == savedText)
                Button("Enregistrer") { save() }
                    .keyboardShortcut("s", modifiers: .command)
                    .buttonStyle(.borderedProminent)
                    .disabled(text == savedText)
            }
            .padding(10)
        }
        .task(id: item.id) {
            do {
                let note = try await model.readNote(item)
                text = note
                savedText = note
                loaded = true
            } catch {
                model.show(error)
            }
        }
        .onDisappear {
            // Les modifications non enregistrées sont enregistrées en quittant la note.
            if loaded && text != savedText { save() }
        }
    }

    private func save() {
        let current = text
        Task {
            if await model.replaceNote(item, with: current) { savedText = current }
        }
    }
}

// MARK: - Champs sensibles

extension View {
    /// Pas de correction automatique ni d'outils d'écriture d'Apple Intelligence.
    @ViewBuilder func sensitiveInput() -> some View {
        self.autocorrectionDisabled().noWritingTools()
    }

    @ViewBuilder func noWritingTools() -> some View {
        if #available(macOS 15.0, *) {
            self.writingToolsBehavior(.disabled)
        } else {
            self
        }
    }
}
