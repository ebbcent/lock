import AppKit
import Foundation
import LockCore
import Observation
import UniformTypeIdentifiers

/// Entrée de la barre latérale.
enum SidebarItem: Hashable {
    case all
    case kind(ItemKind)
    case tag(String)
}

/// État de l'application et accès au coffre.
///
/// Toutes les opérations sur le coffre (dérivation de clé, chiffrement)
/// s'exécutent sur une file série en arrière-plan, pour ne jamais figer
/// l'interface ; l'interface est désactivée pendant ce temps.
@MainActor
@Observable
final class AppModel {
    enum Screen: Equatable {
        case welcome, create, recoveryKey, unlock, main
    }

    static let vaultType = UTType(exportedAs: "io.github.ebbcent.lock.vault")
    static let backupType = UTType(exportedAs: "io.github.ebbcent.lock.backup")
    private static let bookmarkKey = "dernierCoffre"

    var screen: Screen = .welcome
    var vaultURL: URL?
    var items: [VaultItem] = []
    var isBusy = false
    var busyMessage = ""
    var errorMessage: String?
    var toast: String?
    /// Affichée une seule fois après la création, puis oubliée.
    var recoveryKeyText: String?
    /// La clé affichée remplace une ancienne clé (qui ne fonctionne plus).
    var recoveryKeyIsReplacement = false
    /// Sauvegarde choisie, en attente de restauration (feuille dédiée).
    var backupToRestore: URL?
    /// Dernier verrouillage automatique, pour l'expliquer sur l'écran de déverrouillage.
    var lastAutoLockReason: String?
    #if DEBUG
    /// Mode démonstration : incrémenté pour ouvrir la fenêtre Réglages.
    var demoSettingsRequest = 0
    #endif

    var sidebarSelection: SidebarItem? = .kind(.document)
    var selectedItemID: VaultItem.ID?
    var searchText = ""
    var sortOrder = [KeyPathComparator(\VaultItem.name)]

    @ObservationIgnored private var vault: Vault?
    @ObservationIgnored private var accessedURL: URL?
    @ObservationIgnored private let queue = DispatchQueue(label: "lock.coffre", qos: .userInitiated)
    @ObservationIgnored private var toastTask: Task<Void, Never>?
    @ObservationIgnored private(set) var autoLock: AutoLock!

    init() {
        if let url = restoreBookmark() {
            vaultURL = url
            screen = .unlock
        }
        autoLock = AutoLock { [weak self] reason in self?.autoLockFired(reason) }
        autoLock.pausesInactivity = { [weak self] in self?.screen == .recoveryKey }
        autoLock.start()
    }

    var isOpen: Bool { vault != nil }

    /// Paramètres Argon2id actuels du coffre ouvert, en clair (aucun secret).
    var kdfSummary: String? { vault?.header.kdf.parameters.summary }

    // MARK: - Listes affichées

    var filteredItems: [VaultItem] {
        var result = items
        switch sidebarSelection {
        case .kind(let kind)?: result = result.filter { $0.kind == kind }
        case .tag(let tag)?: result = result.filter { $0.tags.contains(tag) }
        case .all?, nil: break
        }
        let query = searchText.trimmingCharacters(in: .whitespaces)
        if !query.isEmpty {
            result = result.filter {
                $0.name.localizedCaseInsensitiveContains(query)
                    || $0.tags.contains(where: { $0.localizedCaseInsensitiveContains(query) })
            }
        }
        return result.sorted(using: sortOrder)
    }

    var allTags: [String] {
        Array(Set(items.flatMap(\.tags))).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    var selectedItem: VaultItem? {
        items.first { $0.id == selectedItemID }
    }

    var vaultName: String {
        vaultURL?.deletingPathExtension().lastPathComponent ?? "Coffre"
    }

    func count(of kind: ItemKind) -> Int { items.filter { $0.kind == kind }.count }

    // MARK: - Création, ouverture, verrouillage

    /// `parameters` nil : réglage automatique selon ce Mac (voir DECISIONS.md, D16).
    func createVault(at url: URL, password: String, parameters: Argon2idParameters? = nil) async {
        let secret = SecureBytes(normalizedUTF8: password)
        do {
            let chosen = try await kdfParameters(parameters)
            let (vault, recoveryKey) = try await run("Création du coffre…") {
                try Vault.create(at: url, password: secret, parameters: chosen)
            }
            secret.wipe()
            recoveryKeyText = recoveryKey.displayString()
            recoveryKeyIsReplacement = false
            attach(vault, at: url)
            screen = .recoveryKey
        } catch {
            secret.wipe()
            show(error)
        }
    }

    /// Après la clé de récupération : elle est retirée de l'état de l'app.
    func finishRecoveryKey() {
        recoveryKeyText = nil
        recoveryKeyIsReplacement = false
        autoLock.noteActivity()
        screen = .main
    }

    /// Remplace la clé de récupération ; la nouvelle s'affiche une seule fois.
    func regenerateRecoveryKey() async {
        guard let vault else { return }
        do {
            let key = try await run("Nouvelle clé de récupération…") { try vault.regenerateRecoveryKey() }
            recoveryKeyText = key.displayString()
            recoveryKeyIsReplacement = true
            screen = .recoveryKey
        } catch {
            show(error)
        }
    }

    func chooseVaultToOpen(_ url: URL) {
        vaultURL = url
        screen = .unlock
    }

    func unlock(password: String) async {
        guard let url = vaultURL else { return }
        let secret = SecureBytes(normalizedUTF8: password)
        let accessing = url.startAccessingSecurityScopedResource()
        do {
            let vault = try await run("Déverrouillage…") { try Vault.open(at: url, password: secret) }
            secret.wipe()
            attach(vault, at: url, alreadyAccessing: accessing)
            screen = .main
        } catch {
            secret.wipe()
            if accessing { url.stopAccessingSecurityScopedResource() }
            show(error)
        }
    }

    func recover(recoveryKey text: String, newPassword: String) async -> Bool {
        guard let url = vaultURL else { return false }
        let secret = SecureBytes(normalizedUTF8: newPassword)
        let accessing = url.startAccessingSecurityScopedResource()
        do {
            let parameters = try await kdfParameters(nil)
            let vault = try await run("Récupération…") { () -> Vault in
                let key = try RecoveryKey(parsing: text)
                let vault = try Vault.open(at: url, recoveryKey: key)
                do {
                    try vault.changePassword(to: secret, parameters: parameters)
                } catch {
                    vault.lock()
                    throw error
                }
                return vault
            }
            secret.wipe()
            attach(vault, at: url, alreadyAccessing: accessing)
            screen = .main
            showToast("Nouveau mot de passe enregistré.")
            return true
        } catch {
            secret.wipe()
            if accessing { url.stopAccessingSecurityScopedResource() }
            show(error)
            return false
        }
    }

    func changePassword(current: String, new: String) async -> Bool {
        guard let vault else { return false }
        let currentSecret = SecureBytes(normalizedUTF8: current)
        let newSecret = SecureBytes(normalizedUTF8: new)
        defer { currentSecret.wipe(); newSecret.wipe() }
        do {
            // Vérifie l'ancien mot de passe sans rouvrir le coffre (déjà verrouillé par nous).
            let header = vault.header
            try await run("Vérification…") { _ = try VaultKeyring.unlock(header: header, password: currentSecret) }
            let parameters = try await kdfParameters(nil)
            try await run("Changement du mot de passe…") { try vault.changePassword(to: newSecret, parameters: parameters) }
            showToast("Mot de passe changé.")
            return true
        } catch {
            show(error)
            return false
        }
    }

    /// Verrouille : clé effacée, liste vidée, presse-papiers nettoyé s'il contient une de nos copies.
    func lock() {
        lastAutoLockReason = nil
        vault?.lock()
        vault = nil
        items = []
        selectedItemID = nil
        searchText = ""
        recoveryKeyText = nil
        recoveryKeyIsReplacement = false
        SecureClipboard.clearIfOwned()
        if let url = accessedURL {
            url.stopAccessingSecurityScopedResource()
            accessedURL = nil
        }
        screen = vaultURL == nil ? .welcome : .unlock
    }

    func forgetVault() {
        lock()
        vaultURL = nil
        UserDefaults.standard.removeObject(forKey: Self.bookmarkKey)
        screen = .welcome
    }

    // MARK: - Éléments

    func addDocuments(_ urls: [URL]) async {
        guard let vault else { return }
        var added: VaultItem?
        for url in urls {
            let accessing = url.startAccessingSecurityScopedResource()
            defer { if accessing { url.stopAccessingSecurityScopedResource() } }
            do {
                added = try await run("Chiffrement de « \(url.lastPathComponent) »…") { () -> VaultItem in
                    let descriptor = open(url.path, O_RDONLY | O_CLOEXEC)
                    guard descriptor >= 0 else { throw LockError.io(errno) }
                    defer { close(descriptor) }
                    var info = stat()
                    if fstat(descriptor, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR {
                        throw VaultError.invalidName
                    }
                    return try vault.add(
                        from: FileDescriptorSource(descriptor: descriptor), kind: .document,
                        name: url.deletingPathExtension().lastPathComponent, originalFilename: url.lastPathComponent
                    )
                }
            } catch {
                show(error, context: url.lastPathComponent)
            }
        }
        refresh()
        if let added { select(added) }
        if added != nil {
            showToast("Ajouté. Le fichier d'origine est toujours sur le disque : supprime-le si nécessaire.")
        }
    }

    /// Ajout de contenu en mémoire (secret, note, données de démonstration).
    @discardableResult
    func add(content: SecureBytes, kind: ItemKind, name: String, tags: [String] = [], originalFilename: String? = nil) async -> VaultItem? {
        guard let vault else { return nil }
        do {
            let item = try await run("Chiffrement…") {
                try vault.add(from: SecureBytesSource(content), kind: kind, name: name, tags: tags,
                              originalFilename: originalFilename)
            }
            refresh()
            select(item)
            return item
        } catch {
            show(error)
            return nil
        }
    }

    func addSecret(name: String, record: SecretRecord, tags: [String]) async -> VaultItem? {
        do {
            return await add(content: try record.encoded(), kind: .secret, name: name, tags: tags)
        } catch {
            show(error)
            return nil
        }
    }

    func addNote(name: String, text: String, tags: [String]) async -> VaultItem? {
        await add(content: SecureBytes(copying: Array(text.utf8)), kind: .note, name: name, tags: tags)
    }

    func readContent(of item: VaultItem, maxSize: Int64 = 64 * 1024 * 1024) async throws -> SecureBytes {
        guard let vault else { throw VaultError.vaultLocked }
        return try await run(nil) { try vault.readContent(of: item, maxSize: maxSize) }
    }

    func readSecret(_ item: VaultItem) async throws -> SecretRecord {
        SecretRecord.decode(try await readContent(of: item))
    }

    func readNote(_ item: VaultItem) async throws -> String {
        let bytes = try await readContent(of: item)
        return bytes.withUnsafeBytes { String(decoding: $0, as: UTF8.self) }
    }

    func replaceSecret(_ item: VaultItem, with record: SecretRecord) async -> Bool {
        do {
            return await replace(item, with: try record.encoded())
        } catch {
            show(error)
            return false
        }
    }

    func replaceNote(_ item: VaultItem, with text: String) async -> Bool {
        await replace(item, with: SecureBytes(copying: Array(text.utf8)))
    }

    private func replace(_ item: VaultItem, with content: SecureBytes) async -> Bool {
        guard let vault else { return false }
        do {
            try await run("Enregistrement…") { _ = try vault.replaceContent(of: item, from: SecureBytesSource(content)) }
            content.wipe()
            refresh()
            return true
        } catch {
            show(error)
            return false
        }
    }

    func updateMetadata(_ item: VaultItem, name: String, tags: [String]) async {
        guard let vault else { return }
        do {
            try await run("Enregistrement…") { _ = try vault.updateMetadata(of: item, name: name, tags: tags) }
            refresh()
        } catch {
            show(error)
        }
    }

    func remove(_ item: VaultItem) async {
        guard let vault else { return }
        do {
            try await run("Suppression…") { try vault.remove(item) }
            if selectedItemID == item.id { selectedItemID = nil }
            refresh()
        } catch {
            show(error)
        }
    }

    /// Exporte en clair vers l'emplacement choisi dans la fenêtre Enregistrer.
    func export(_ item: VaultItem, to url: URL) async {
        guard let vault else { return }
        do {
            try await run("Export…") {
                // La fenêtre Enregistrer a déjà demandé confirmation pour remplacer.
                if FileManager.default.fileExists(atPath: url.path) {
                    try FileManager.default.removeItem(at: url)
                }
                try vault.extract(item, toNewFileAt: url)
            }
            showToast("Exporté en clair. Pense à supprimer le fichier après usage.")
        } catch {
            show(error)
        }
    }

    // MARK: - Sauvegarde du coffre entier

    /// Écrit une sauvegarde chiffrée (.lockbackup) à l'emplacement choisi.
    func exportBackup(to url: URL) async {
        guard let vault else { return }
        do {
            try await run("Sauvegarde du coffre…") {
                // La fenêtre Enregistrer a déjà demandé confirmation pour remplacer.
                if FileManager.default.fileExists(atPath: url.path) {
                    try FileManager.default.removeItem(at: url)
                }
                try VaultBackup.write(vault, toNewFileAt: url)
            }
            showToast("Sauvegarde chiffrée enregistrée. Elle s'ouvre avec le mot de passe ou la clé de récupération actuels.")
        } catch {
            show(error)
        }
    }

    /// Restaure une sauvegarde dans un nouveau coffre, puis propose de l'ouvrir.
    /// `secret` est le mot de passe, ou la clé de récupération si `useRecoveryKey`.
    func restoreBackup(from backupURL: URL, to destination: URL, secret: String, useRecoveryKey: Bool) async -> Bool {
        let password = useRecoveryKey ? nil : SecureBytes(normalizedUTF8: secret)
        defer { password?.wipe() }
        do {
            try await run("Restauration et vérification…") {
                if let password {
                    try VaultBackup.restore(from: backupURL, to: destination, password: password)
                } else {
                    try VaultBackup.restore(from: backupURL, to: destination, recoveryKey: try RecoveryKey(parsing: secret))
                }
            }
            lock()
            vaultURL = destination
            screen = .unlock
            showToast("Coffre restauré et vérifié. Déverrouille-le pour l'ouvrir.")
            return true
        } catch {
            show(error)
            return false
        }
    }

    func checkIntegrity() async {
        guard let vault else { return }
        do {
            let report = try await run("Vérification de tout le coffre…") { try vault.check() }
            if report.isHealthy {
                showToast("Coffre intact : \(report.checkedItems) élément(s) vérifié(s).")
            } else {
                var lines: [String] = []
                lines += report.missing.map { "Manquant : \($0.name)" }
                lines += report.corrupted.map { "Altéré : \($0.name)" }
                if !report.orphans.isEmpty { lines.append("\(report.orphans.count) fichier(s) orphelin(s)") }
                if !report.temporaryFiles.isEmpty { lines.append("\(report.temporaryFiles.count) fichier(s) temporaire(s)") }
                errorMessage = "Le coffre présente des problèmes :\n" + lines.joined(separator: "\n")
            }
        } catch {
            show(error)
        }
    }

    func copyToClipboard(_ value: String, label: String) {
        SecureClipboard.copy(value)
        showToast("\(label) copié. Effacé du presse-papiers dans \(Int(SecureClipboard.clearDelay)) s.")
    }

    func select(_ item: VaultItem) {
        if case .kind(let kind)? = sidebarSelection, kind != item.kind { sidebarSelection = .kind(item.kind) }
        if case .tag(let tag)? = sidebarSelection, !item.tags.contains(tag) { sidebarSelection = .kind(item.kind) }
        selectedItemID = item.id
    }

    // MARK: - Interne

    private func autoLockFired(_ reason: AutoLock.Reason) {
        guard vault != nil else { return }
        lock()
        lastAutoLockReason = reason.rawValue
    }

    /// Paramètres imposés, ou mesurés sur ce Mac (environ une seconde de calcul).
    private func kdfParameters(_ forced: Argon2idParameters?) async throws -> Argon2idParameters {
        if let forced { return forced }
        return try await run("Réglage de la protection pour ce Mac…") { try Argon2idParameters.calibrated() }
    }

    private func attach(_ vault: Vault, at url: URL, alreadyAccessing: Bool = false) {
        self.vault = vault
        vaultURL = url
        if alreadyAccessing { accessedURL = url }
        lastAutoLockReason = nil
        autoLock.noteActivity()
        saveBookmark(for: url)
        refresh()
    }

    private func refresh() {
        items = vault?.items ?? []
        if let id = selectedItemID, !items.contains(where: { $0.id == id }) { selectedItemID = nil }
    }

    /// Exécute un travail sur la file du coffre et attend son résultat.
    private func run<T>(_ message: String?, _ work: @escaping () throws -> T) async throws -> T {
        if let message {
            isBusy = true
            busyMessage = message
        }
        defer { if message != nil { isBusy = false } }
        return try await withCheckedThrowingContinuation { continuation in
            queue.async {
                continuation.resume(with: Result { try work() })
            }
        }
    }

    func show(_ error: Error, context: String? = nil) {
        let description = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        errorMessage = context.map { "\($0) : \(description)" } ?? description
    }

    func showToast(_ message: String) {
        toast = message
        toastTask?.cancel()
        toastTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(4))
            if !Task.isCancelled { self?.toast = nil }
        }
    }

    /// Le dernier coffre est mémorisé par un signet de sécurité du bac à sable :
    /// il révèle l'emplacement du coffre, jamais son contenu.
    private func saveBookmark(for url: URL) {
        if let data = try? url.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil) {
            UserDefaults.standard.set(data, forKey: Self.bookmarkKey)
        }
    }

    private func restoreBookmark() -> URL? {
        guard let data = UserDefaults.standard.data(forKey: Self.bookmarkKey) else { return nil }
        var stale = false
        return try? URL(resolvingBookmarkData: data, options: .withSecurityScope,
                        relativeTo: nil, bookmarkDataIsStale: &stale)
    }
}
