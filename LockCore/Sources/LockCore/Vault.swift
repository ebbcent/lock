import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// Erreurs liées au coffre (dossier, index, éléments).
public enum VaultError: Error, Equatable {
    case vaultAlreadyExists(String)
    case notAVault(String)
    case vaultBusy
    case vaultLocked
    case indexTampered
    case itemNotFound(String)
    case ambiguousItem(String)
    case itemMissing(String)
    case outputExists(String)
    case invalidName
    case itemTooLarge
}

extension VaultError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .vaultAlreadyExists(let path):
            return "Un fichier ou un dossier existe déjà à cet emplacement : \(path)"
        case .notAVault(let path):
            return "Ce dossier n'est pas un coffre : \(path)"
        case .vaultBusy:
            return "Le coffre est déjà ouvert par un autre programme."
        case .vaultLocked:
            return "Le coffre est verrouillé."
        case .indexTampered:
            return "L'index du coffre est altéré ou corrompu : il a été refusé."
        case .itemNotFound(let query):
            return "Aucun élément ne correspond à « \(query) »."
        case .ambiguousItem(let query):
            return "Plusieurs éléments correspondent à « \(query) » : précise l'identifiant."
        case .itemMissing(let name):
            return "Le fichier chiffré de « \(name) » est introuvable dans le coffre."
        case .outputExists(let path):
            return "Le fichier de sortie existe déjà, il n'a pas été écrasé : \(path)"
        case .invalidName:
            return "Le nom ne peut pas être vide."
        case .itemTooLarge:
            return "Élément trop volumineux pour être affiché : exporte-le."
        }
    }
}

/// Résultat de `Vault.check()`.
public struct VaultCheckReport: Equatable {
    /// Éléments indexés dont le fichier chiffré manque.
    public var missing: [VaultItem] = []
    /// Éléments dont le fichier chiffré est altéré, tronqué ou illisible.
    public var corrupted: [VaultItem] = []
    /// Fichiers chiffrés présents mais absents de l'index (après une panne, par exemple).
    public var orphans: [String] = []
    /// Fichiers temporaires restés après une écriture interrompue.
    public var temporaryFiles: [String] = []
    public var checkedItems = 0

    public var isHealthy: Bool { missing.isEmpty && corrupted.isEmpty && orphans.isEmpty && temporaryFiles.isEmpty }
}

/// Coffre déverrouillé.
///
/// Organisation du dossier :
///
///     Nom.vault/
///       header.json            en-tête, sans secret
///       index.enc              index chiffré (noms, tags, dates, types, tailles)
///       objects/<id>.enc       un fichier chiffré par élément
///       .metadata_never_index  demande à Spotlight de ne pas indexer le dossier
///       .lock                  verrou contre deux ouvertures simultanées
///
/// Tant que l'objet est ouvert, il garde un verrou exclusif sur le dossier.
/// `lock()` efface la clé maître et libère le verrou.
public final class Vault {
    static let headerName = "header.json"
    static let indexName = "index.enc"
    static let objectsName = "objects"
    static let lockName = ".lock"
    static let spotlightMarkerName = ".metadata_never_index"

    public let url: URL
    public private(set) var header: VaultHeader
    private let masterKey: MasterKey
    private var index: VaultIndex
    private var lockDescriptor: Int32?

    public var items: [VaultItem] { index.items }
    public var isLocked: Bool { lockDescriptor == nil }

    private var objectsURL: URL { url.appendingPathComponent(Self.objectsName, isDirectory: true) }
    private var indexURL: URL { url.appendingPathComponent(Self.indexName) }

    // MARK: - Création et ouverture

    /// Crée un coffre vide. La clé de récupération renvoyée doit être montrée
    /// une seule fois à l'utilisateur.
    public static func create(
        at url: URL,
        password: SecureBytes,
        parameters: Argon2idParameters = .recommended
    ) throws -> (vault: Vault, recoveryKey: RecoveryKey) {
        let fileManager = FileManager.default
        guard !fileManager.fileExists(atPath: url.path) else {
            throw VaultError.vaultAlreadyExists(url.path)
        }
        let restricted: [FileAttributeKey: Any] = [.posixPermissions: 0o700]
        try fileManager.createDirectory(at: url, withIntermediateDirectories: false, attributes: restricted)
        var succeeded = false
        defer { if !succeeded { try? fileManager.removeItem(at: url) } }

        try fileManager.createDirectory(
            at: url.appendingPathComponent(objectsName, isDirectory: true),
            withIntermediateDirectories: false, attributes: restricted
        )
        fileManager.createFile(atPath: url.appendingPathComponent(spotlightMarkerName).path, contents: Data())
        let lockDescriptor = try FileSystem.acquireLock(at: url.appendingPathComponent(lockName))

        let creation: VaultKeyring.Creation
        do {
            creation = try VaultKeyring.create(password: password, parameters: parameters)
            try FileSystem.writeAtomically(try creation.header.encoded(), to: url.appendingPathComponent(headerName))
        } catch {
            FileSystem.releaseLock(lockDescriptor)
            throw error
        }
        // À partir d'ici, le verrou appartient à l'objet : il le libère lui-même.
        let vault = Vault(url: url, header: creation.header, masterKey: creation.masterKey,
                          index: .empty, lockDescriptor: lockDescriptor)
        do {
            try vault.saveIndex()
        } catch {
            vault.lock()
            throw error
        }
        succeeded = true
        return (vault, creation.recoveryKey)
    }

    /// Ouvre le coffre avec le mot de passe.
    public static func open(at url: URL, password: SecureBytes) throws -> Vault {
        try open(at: url) { header in try VaultKeyring.unlock(header: header, password: password) }
    }

    /// Ouvre le coffre avec la clé de récupération.
    public static func open(at url: URL, recoveryKey: RecoveryKey) throws -> Vault {
        try open(at: url) { header in try VaultKeyring.unlock(header: header, recoveryKey: recoveryKey) }
    }

    private static func open(at url: URL, unlock: (VaultHeader) throws -> MasterKey) throws -> Vault {
        let headerURL = url.appendingPathComponent(headerName)
        guard FileManager.default.fileExists(atPath: headerURL.path) else {
            throw VaultError.notAVault(url.path)
        }
        let lockDescriptor = try FileSystem.acquireLock(at: url.appendingPathComponent(lockName))
        do {
            let header = try VaultHeader.decode(try FileSystem.readFile(at: headerURL))
            let masterKey = try unlock(header)
            let index = try loadIndex(at: url.appendingPathComponent(indexName), masterKey: masterKey)
            return Vault(url: url, header: header, masterKey: masterKey, index: index, lockDescriptor: lockDescriptor)
        } catch {
            FileSystem.releaseLock(lockDescriptor)
            throw error
        }
    }

    /// Ouvre avec une clé maître déjà obtenue (vérification d'une restauration).
    static func open(at url: URL, masterKey: MasterKey) throws -> Vault {
        try open(at: url) { header in
            guard header.vaultID == masterKey.vaultID else { throw LockError.invalidFormat("clé maître d'un autre coffre") }
            return masterKey
        }
    }

    private init(url: URL, header: VaultHeader, masterKey: MasterKey, index: VaultIndex, lockDescriptor: Int32) {
        self.url = url
        self.header = header
        self.masterKey = masterKey
        self.index = index
        self.lockDescriptor = lockDescriptor
    }

    deinit {
        lock()
    }

    /// Verrouille : efface la clé maître et libère le dossier.
    /// L'objet devient inutilisable ; il faut rouvrir le coffre.
    public func lock() {
        masterKey.wipe()
        index.items.removeAll()
        if let descriptor = lockDescriptor {
            FileSystem.releaseLock(descriptor)
            lockDescriptor = nil
        }
    }

    // MARK: - Éléments

    /// Ajoute un élément dont le contenu est lu depuis `source`.
    @discardableResult
    public func add(
        from source: ByteSource,
        kind: ItemKind,
        name: String,
        tags: [String] = [],
        originalFilename: String? = nil
    ) throws -> VaultItem {
        try ensureUnlocked()
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanName.isEmpty else { throw VaultError.invalidName }

        let fileID = MasterKey.newFileID()
        let objectURL = self.objectURL(forID: fileID.hexString)
        let counter = CountingSource(source)
        // 1. Le contenu chiffré d'abord : une panne laisse au pire un orphelin.
        try FileSystem.writeAtomically(to: objectURL) { sink in
            try FileCipher.encrypt(
                from: counter, to: sink,
                key: try masterKey.fileKey(fileID: fileID),
                associatedData: masterKey.fileAssociatedData(fileID: fileID)
            )
        }
        let now = Date()
        let item = VaultItem(
            id: fileID.hexString, kind: kind, name: cleanName,
            tags: Self.cleanTags(tags), originalFilename: originalFilename,
            created: now, modified: now, size: counter.count
        )
        // 2. Puis l'index.
        var updated = index
        updated.items.append(item)
        do {
            try saveIndex(updated)
        } catch {
            try? FileManager.default.removeItem(at: objectURL)
            throw error
        }
        return item
    }

    /// Déchiffre un élément vers `sink`. En cas d'erreur, ce qui a déjà été
    /// écrit doit être jeté (voir `extract(_:toNewFileAt:)` qui s'en charge).
    public func extract(_ item: VaultItem, to sink: ByteSink) throws {
        try ensureUnlocked()
        let current = try resolve(item)
        let objectURL = self.objectURL(forID: current.id)
        let descriptor = Darwin_open(objectURL.path, O_RDONLY | O_CLOEXEC)
        guard descriptor >= 0 else {
            if errno == ENOENT { throw VaultError.itemMissing(current.name) }
            throw LockError.io(errno)
        }
        defer { close(descriptor) }
        try FileCipher.decrypt(
            from: FileDescriptorSource(descriptor: descriptor), to: sink,
            key: try masterKey.fileKey(fileID: current.fileID),
            associatedData: masterKey.fileAssociatedData(fileID: current.fileID)
        )
    }

    /// Déchiffre un élément dans un nouveau fichier (permissions 0600).
    /// Refuse d'écraser un fichier existant ; supprime le fichier si le
    /// déchiffrement échoue (altération, troncature).
    public func extract(_ item: VaultItem, toNewFileAt url: URL) throws {
        try ensureUnlocked()
        try FileSystem.writeNewFile(at: url) { sink in try extract(item, to: sink) }
    }

    /// Déchiffre un élément en mémoire protégée (aperçu, secret, note).
    /// Refuse au-delà de `maxSize` octets.
    public func readContent(of item: VaultItem, maxSize: Int64 = 64 * 1024 * 1024) throws -> SecureBytes {
        try ensureUnlocked()
        let current = try resolve(item)
        guard current.size <= maxSize, current.size >= 0 else { throw VaultError.itemTooLarge }
        let sink = SecureBytesSink(capacity: Int(current.size))
        try extract(current, to: sink)
        guard sink.count == Int(current.size) else { throw LockError.authenticationFailed }
        return sink.bytes
    }

    /// Remplace le contenu d'un élément (note ou secret modifié). Le nouveau
    /// contenu est chiffré avec la même clé de fichier, mais sous un nouvel
    /// en-tête secretstream aléatoire, puis il remplace l'ancien de façon atomique.
    @discardableResult
    public func replaceContent(of item: VaultItem, from source: ByteSource) throws -> VaultItem {
        try ensureUnlocked()
        let current = try resolve(item)
        guard let position = index.items.firstIndex(where: { $0.id == current.id }) else {
            throw VaultError.itemNotFound(current.name)
        }
        let counter = CountingSource(source)
        try FileSystem.writeAtomically(to: objectURL(forID: current.id)) { sink in
            try FileCipher.encrypt(
                from: counter, to: sink,
                key: try masterKey.fileKey(fileID: current.fileID),
                associatedData: masterKey.fileAssociatedData(fileID: current.fileID)
            )
        }
        var updated = index
        updated.items[position].size = counter.count
        updated.items[position].modified = Date()
        try saveIndex(updated)
        return updated.items[position]
    }

    /// Modifie le nom ou les tags d'un élément.
    @discardableResult
    public func updateMetadata(of item: VaultItem, name: String? = nil, tags: [String]? = nil) throws -> VaultItem {
        try ensureUnlocked()
        let current = try resolve(item)
        guard let position = index.items.firstIndex(where: { $0.id == current.id }) else {
            throw VaultError.itemNotFound(current.name)
        }
        var updated = index
        if let name {
            let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleanName.isEmpty else { throw VaultError.invalidName }
            updated.items[position].name = cleanName
        }
        if let tags { updated.items[position].tags = Self.cleanTags(tags) }
        updated.items[position].modified = Date()
        try saveIndex(updated)
        return updated.items[position]
    }

    /// Supprime un élément : retiré de l'index d'abord, puis fichier chiffré supprimé.
    /// Si la suppression du fichier échoue, il reste un orphelin que `check()` signale.
    public func remove(_ item: VaultItem) throws {
        try ensureUnlocked()
        let current = try resolve(item)
        var updated = index
        updated.items.removeAll { $0.id == current.id }
        try saveIndex(updated)
        try? FileManager.default.removeItem(at: objectURL(forID: current.id))
    }

    /// Retrouve un élément par nom exact, puis par début d'identifiant (4 caractères au moins).
    public func find(_ query: String) throws -> VaultItem {
        try ensureUnlocked()
        let byName = index.items.filter { $0.name == query }
        if byName.count == 1 { return byName[0] }
        if byName.count > 1 { throw VaultError.ambiguousItem(query) }
        let lower = query.lowercased()
        if lower.count >= 4 {
            let byID = index.items.filter { $0.id.hasPrefix(lower) }
            if byID.count == 1 { return byID[0] }
            if byID.count > 1 { throw VaultError.ambiguousItem(query) }
        }
        throw VaultError.itemNotFound(query)
    }

    // MARK: - Mot de passe

    /// Change le mot de passe. Aucun fichier n'est rechiffré ; la clé de
    /// récupération reste valable.
    public func changePassword(to newPassword: SecureBytes, parameters: Argon2idParameters = .recommended) throws {
        try ensureUnlocked()
        let updated = try VaultKeyring.changePassword(
            header: header, masterKey: masterKey, newPassword: newPassword, parameters: parameters
        )
        try FileSystem.writeAtomically(try updated.encoded(), to: url.appendingPathComponent(Self.headerName))
        header = updated
    }

    /// Remplace la clé de récupération par une nouvelle : l'ancienne ne permet
    /// plus d'ouvrir le coffre. La nouvelle doit être montrée une seule fois.
    public func regenerateRecoveryKey() throws -> RecoveryKey {
        try ensureUnlocked()
        let (updated, recoveryKey) = try VaultKeyring.replaceRecoveryKey(header: header, masterKey: masterKey)
        try FileSystem.writeAtomically(try updated.encoded(), to: url.appendingPathComponent(Self.headerName))
        header = updated
        return recoveryKey
    }

    /// Éléments nécessaires à une sauvegarde : en-tête, copie de la clé maître,
    /// index chiffré et fichiers chiffrés des éléments indexés (pas les orphelins).
    func backupParts() throws -> (header: VaultHeader, masterKey: MasterKey, entries: [ArchiveSource.Entry]) {
        try ensureUnlocked()
        var entries = [ArchiveSource.Entry(name: Self.indexName, url: indexURL)]
        for item in index.items {
            guard item.hasValidID else { throw VaultError.indexTampered }
            entries.append(.init(name: "\(Self.objectsName)/\(item.id).enc", url: objectURL(forID: item.id)))
        }
        return (header, masterKey, entries)
    }

    // MARK: - Vérification

    /// Déchiffre chaque élément sans rien écrire, et repère les fichiers en trop.
    public func check() throws -> VaultCheckReport {
        try ensureUnlocked()
        var report = VaultCheckReport()
        for item in index.items {
            report.checkedItems += 1
            do {
                try extract(item, to: DiscardingSink())
            } catch VaultError.itemMissing(_) {
                report.missing.append(item)
            } catch {
                report.corrupted.append(item)
            }
        }
        let known = Set(index.items.map { "\($0.id).enc" })
        let objectNames = (try? FileManager.default.contentsOfDirectory(atPath: objectsURL.path)) ?? []
        for name in objectNames.sorted() {
            if name.hasPrefix(".tmp-") {
                report.temporaryFiles.append("\(Self.objectsName)/\(name)")
            } else if !known.contains(name) {
                report.orphans.append("\(Self.objectsName)/\(name)")
            }
        }
        let rootNames = (try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? []
        report.temporaryFiles += rootNames.filter { $0.hasPrefix(".tmp-") }.sorted()
        return report
    }

    // MARK: - Interne

    private func ensureUnlocked() throws {
        guard !isLocked else { throw VaultError.vaultLocked }
    }

    /// Version à jour d'un élément (l'appelant peut détenir une copie ancienne).
    private func resolve(_ item: VaultItem) throws -> VaultItem {
        guard let current = index.items.first(where: { $0.id == item.id }), current.hasValidID else {
            throw VaultError.itemNotFound(item.name)
        }
        return current
    }

    private func objectURL(forID id: String) -> URL {
        objectsURL.appendingPathComponent("\(id).enc")
    }

    private static func cleanTags(_ tags: [String]) -> [String] {
        var seen = Set<String>()
        return tags
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    private func indexAssociatedData() -> Data {
        Self.indexAssociatedData(vaultID: header.vaultID)
    }

    private static func indexAssociatedData(vaultID: Data) -> Data {
        var ad = Data("LOCK-INDEX".utf8)
        ad.appendLengthPrefixed(vaultID)
        return ad
    }

    private func saveIndex(_ newIndex: VaultIndex? = nil) throws {
        let target = newIndex ?? index
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = .sortedKeys
        var json = try encoder.encode(target)
        let plaintext = SecureBytes(copying: json)
        json.resetBytes(in: 0..<json.count)
        let box = try AEAD.seal(plaintext, key: try masterKey.indexKey(), associatedData: indexAssociatedData())
        try FileSystem.writeAtomically(box, to: indexURL)
        index = target
    }

    private static func loadIndex(at url: URL, masterKey: MasterKey) throws -> VaultIndex {
        let box = try FileSystem.readFile(at: url)
        let plaintext: SecureBytes
        do {
            plaintext = try AEAD.open(box, key: try masterKey.indexKey(),
                                      associatedData: indexAssociatedData(vaultID: masterKey.vaultID))
        } catch LockError.authenticationFailed {
            throw VaultError.indexTampered
        }
        var json = plaintext.unprotectedData()
        defer { json.resetBytes(in: 0..<json.count) }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let index = try? decoder.decode(VaultIndex.self, from: json) else {
            throw VaultError.indexTampered
        }
        guard index.formatVersion == VaultIndex.currentFormatVersion else {
            throw LockError.unsupportedVersion(index.formatVersion)
        }
        guard index.items.allSatisfy(\.hasValidID) else { throw VaultError.indexTampered }
        return index
    }
}

/// `open` est masqué par la méthode statique `Vault.open` : on passe par ce relais.
private func Darwin_open(_ path: String, _ flags: Int32) -> Int32 {
    open(path, flags)
}
