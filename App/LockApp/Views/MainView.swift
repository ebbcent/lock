import LockCore
import SwiftUI

/// Fenêtre principale du coffre ouvert : barre latérale, liste, détail.
struct MainView: View {
    @Environment(AppModel.self) private var model
    @State private var showNewSecret = false
    @State private var showNewNote = false
    @State private var showPasswordChange = false
    @State private var itemToDelete: VaultItem?

    var body: some View {
        @Bindable var model = model
        NavigationSplitView {
            Sidebar()
                .navigationSplitViewColumnWidth(min: 190, ideal: 210, max: 280)
        } content: {
            ItemList(itemToDelete: $itemToDelete)
                .navigationSplitViewColumnWidth(min: 300, ideal: 380)
        } detail: {
            if let item = model.selectedItem {
                ItemDetail(item: item, itemToDelete: $itemToDelete)
                    .id(item.id)
            } else {
                ContentUnavailableView("Aucun élément sélectionné", systemImage: "lock.doc",
                                       description: Text("Choisis un élément dans la liste, ou glisse des fichiers pour les ajouter."))
            }
        }
        .navigationTitle(model.vaultName)
        .searchable(text: $model.searchText, placement: .toolbar, prompt: "Rechercher")
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Menu {
                    Button("Document…", systemImage: "doc") {
                        let urls = Panels.chooseDocuments()
                        if !urls.isEmpty { Task { await model.addDocuments(urls) } }
                    }
                    Button("Secret…", systemImage: "key") { showNewSecret = true }
                    Button("Note…", systemImage: "note.text") { showNewNote = true }
                } label: {
                    Label("Ajouter", systemImage: "plus")
                }
                .help("Ajouter un document, un secret ou une note")

                Menu {
                    Button("Vérifier l'intégrité du coffre", systemImage: "checkmark.shield") {
                        Task { await model.checkIntegrity() }
                    }
                    Button("Changer le mot de passe…", systemImage: "key.viewfinder") { showPasswordChange = true }
                } label: {
                    Label("Coffre", systemImage: "ellipsis.circle")
                }

                Button {
                    model.lock()
                } label: {
                    Label("Verrouiller", systemImage: "lock.fill")
                }
                .help("Verrouiller le coffre (⌘L)")
            }
        }
        .sheet(isPresented: $showNewSecret) { NewSecretSheet() }
        .sheet(isPresented: $showNewNote) { NewNoteSheet() }
        .sheet(isPresented: $showPasswordChange) { ChangePasswordSheet() }
        .confirmationDialog(
            "Supprimer « \(itemToDelete?.name ?? "") » du coffre ?",
            isPresented: Binding(get: { itemToDelete != nil }, set: { if !$0 { itemToDelete = nil } }),
            titleVisibility: .visible
        ) {
            Button("Supprimer", role: .destructive) {
                if let item = itemToDelete { Task { await model.remove(item) } }
                itemToDelete = nil
            }
        } message: {
            Text("Cette action est définitive.")
        }
    }
}

// MARK: - Barre latérale

struct Sidebar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        List(selection: $model.sidebarSelection) {
            Section("Coffre") {
                sidebarRow("Documents", icon: "doc.fill", count: model.count(of: .document), tag: .kind(.document))
                sidebarRow("Secrets", icon: "key.fill", count: model.count(of: .secret), tag: .kind(.secret))
                sidebarRow("Notes", icon: "note.text", count: model.count(of: .note), tag: .kind(.note))
                sidebarRow("Tout", icon: "tray.full.fill", count: model.items.count, tag: .all)
            }
            if !model.allTags.isEmpty {
                Section("Tags") {
                    ForEach(model.allTags, id: \.self) { tag in
                        sidebarRow(tag, icon: "number", count: model.items.filter { $0.tags.contains(tag) }.count, tag: .tag(tag))
                    }
                }
            }
        }
        .listStyle(.sidebar)
    }

    private func sidebarRow(_ title: String, icon: String, count: Int, tag: SidebarItem) -> some View {
        Label(title, systemImage: icon)
            .badge(count)
            .tag(tag)
    }
}

// MARK: - Liste

struct ItemList: View {
    @Environment(AppModel.self) private var model
    @Binding var itemToDelete: VaultItem?
    @State private var isDropTargeted = false

    var body: some View {
        @Bindable var model = model
        Table(model.filteredItems, selection: $model.selectedItemID, sortOrder: $model.sortOrder) {
            TableColumn("Nom", value: \.name) { item in
                Label {
                    Text(item.name).lineLimit(1)
                } icon: {
                    Image(systemName: ItemStyle.icon(for: item)).foregroundStyle(ItemStyle.color(for: item.kind))
                }
            }
            .width(min: 140, ideal: 220)
            TableColumn("Taille", value: \.size) { item in
                Text(Formatting.size(item.size)).foregroundStyle(.secondary).monospacedDigit()
            }
            .width(min: 60, ideal: 70)
            TableColumn("Modifié", value: \.modified) { item in
                Text(item.modified, format: .dateTime.day().month(.abbreviated).year().hour().minute())
                    .foregroundStyle(.secondary)
            }
            .width(min: 100, ideal: 140)
        }
        .contextMenu(forSelectionType: VaultItem.ID.self) { ids in
            if let id = ids.first, let item = model.items.first(where: { $0.id == id }) {
                if item.kind != .secret {
                    Button("Exporter en clair…", systemImage: "square.and.arrow.up") {
                        ItemActions.export(item, model: model)
                    }
                }
                Divider()
                Button("Supprimer…", systemImage: "trash", role: .destructive) { itemToDelete = item }
            }
        }
        .onDeleteCommand {
            if let item = model.selectedItem { itemToDelete = item }
        }
        .dropDestination(for: URL.self) { urls, _ in
            let files = urls.filter(\.isFileURL)
            guard !files.isEmpty else { return false }
            Task { await model.addDocuments(files) }
            return true
        } isTargeted: { isDropTargeted = $0 }
        .overlay {
            if isDropTargeted {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [6]))
                    .background(Color.accentColor.opacity(0.06), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay {
                        Label("Déposer pour chiffrer dans le coffre", systemImage: "lock.doc")
                            .font(.headline)
                            .foregroundStyle(Color.accentColor)
                    }
                    .padding(8)
                    .allowsHitTesting(false)
            } else if model.filteredItems.isEmpty {
                emptyState
            }
        }
    }

    @ViewBuilder private var emptyState: some View {
        if !model.searchText.isEmpty {
            ContentUnavailableView.search(text: model.searchText)
        } else {
            ContentUnavailableView("Rien ici pour l'instant", systemImage: "tray",
                                   description: Text("Glisse des fichiers dans cette liste, ou utilise le bouton +."))
        }
    }
}

// MARK: - Utilitaires d'affichage

enum ItemStyle {
    static func icon(for item: VaultItem) -> String {
        switch item.kind {
        case .secret: return "key.fill"
        case .note: return "note.text"
        case .document:
            switch DocumentKind(filename: item.originalFilename) {
            case .image: return "photo"
            case .pdf: return "doc.richtext"
            case .text: return "doc.plaintext"
            case .other: return "doc"
            }
        }
    }

    static func color(for kind: ItemKind) -> Color {
        switch kind {
        case .document: return .blue
        case .secret: return .orange
        case .note: return .yellow
        }
    }
}

enum Formatting {
    static func size(_ size: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
    }
}

@MainActor
enum ItemActions {
    static func export(_ item: VaultItem, model: AppModel) {
        let suggested = item.originalFilename ?? (item.kind == .note ? "\(item.name).txt" : item.name)
        if let url = Panels.chooseExportLocation(suggestedName: suggested) {
            Task { await model.export(item, to: url) }
        }
    }
}
