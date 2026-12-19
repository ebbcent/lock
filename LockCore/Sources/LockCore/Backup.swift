import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// Sauvegarde du coffre entier dans un seul fichier, et restauration.
///
/// Format d'un fichier `.lockbackup` :
///
///     "LOCKBAK" 0x01              8 octets   (magie + version)
///     longueur de l'en-tête       4 octets   (UInt32 petit-boutiste)
///     en-tête du coffre (JSON)    sans secret, nécessaire pour déverrouiller
///     flux chiffré (FileCipher)   le contenu de l'archive, voir plus bas
///
/// Le flux est chiffré avec une clé dérivée de la clé maître par HKDF
/// (`lock/v1/backup`). Ses données associées contiennent l'en-tête entier :
/// modifier l'en-tête, un octet du flux, tronquer ou prolonger le fichier fait
/// échouer la restauration.
///
/// Contenu de l'archive (déjà chiffré une première fois dans le coffre) :
/// une suite d'entrées `type (1 octet) | longueur du nom (UInt32) | nom |
/// longueur des données (UInt64) | données`, terminée par une entrée de type 0.
/// Les noms acceptés sont uniquement `index.enc` et `objects/<64 hex>.enc`.
public enum VaultBackup {
    public static let fileExtension = "lockbackup"
    static let magic = Data("LOCKBAK".utf8) + Data([0x01])
    static let maxHeaderLength = 64 * 1024
    static let maxIndexLength: UInt64 = 256 * 1024 * 1024
    static let restoreMarkerName = ".restauration-en-cours"

    enum EntryType: UInt8 {
        case end = 0
        case file = 1
    }

    // MARK: - Sauvegarde

    /// Écrit la sauvegarde d'un coffre ouvert dans un nouveau fichier (0600).
    /// Refuse d'écraser un fichier existant ; supprime le fichier en cas d'erreur.
    public static func write(_ vault: Vault, toNewFileAt url: URL) throws {
        try FileSystem.writeNewFile(at: url) { sink in try write(vault, to: sink) }
    }

    static func write(_ vault: Vault, to sink: ByteSink) throws {
        let parts = try vault.backupParts()
        let headerData = try parts.header.encoded()
        guard headerData.count <= maxHeaderLength else { throw LockError.invalidFormat("en-tête trop long") }

        var preamble = magic
        preamble.appendUInt32(UInt32(headerData.count))
        preamble.append(headerData)
        try preamble.withUnsafeBytes { try sink.write($0) }

        let source = ArchiveSource(entries: parts.entries)
        defer { source.close() }
        try FileCipher.encrypt(
            from: source, to: sink,
            key: try parts.masterKey.backupKey(),
            associatedData: associatedData(headerData: headerData)
        )
    }

    // MARK: - Restauration

    /// Restaure une sauvegarde dans un nouveau dossier, avec le mot de passe.
    public static func restore(from backupURL: URL, to destination: URL, password: SecureBytes) throws {
        try restore(from: backupURL, to: destination) { header in
            try VaultKeyring.unlock(header: header, password: password)
        }
    }

    /// Restaure une sauvegarde dans un nouveau dossier, avec la clé de récupération.
    public static func restore(from backupURL: URL, to destination: URL, recoveryKey: RecoveryKey) throws {
        try restore(from: backupURL, to: destination) { header in
            try VaultKeyring.unlock(header: header, recoveryKey: recoveryKey)
        }
    }

    /// Le dossier de destination ne doit pas exister. Il est créé, rempli,
    /// puis vérifié en entier (chaque élément est déchiffré) ; en cas d'erreur,
    /// il est supprimé. Un fichier marqueur signale une restauration inachevée.
    static func restore(from backupURL: URL, to destination: URL, unlock: (VaultHeader) throws -> MasterKey) throws {
        let fileManager = FileManager.default
        guard !fileManager.fileExists(atPath: destination.path) else {
            throw VaultError.vaultAlreadyExists(destination.path)
        }

        let descriptor = open(backupURL.path, O_RDONLY | O_CLOEXEC)
        guard descriptor >= 0 else { throw LockError.io(errno) }
        defer { close(descriptor) }
        let source = FileDescriptorSource(descriptor: descriptor)

        // Préambule et en-tête.
        var fixed = Data(count: magic.count + 4)
        let fixedRead = try fixed.withUnsafeMutableBytes { try source.read(into: $0) }
        guard fixedRead == fixed.count, fixed.prefix(magic.count) == magic else {
            throw LockError.invalidFormat("ce fichier n'est pas une sauvegarde Lock")
        }
        let headerLength = Int(fixed.readUInt32(at: magic.count))
        guard headerLength > 0, headerLength <= maxHeaderLength else {
            throw LockError.invalidFormat("longueur d'en-tête")
        }
        var headerData = Data(count: headerLength)
        let headerRead = try headerData.withUnsafeMutableBytes { try source.read(into: $0) }
        guard headerRead == headerLength else { throw LockError.truncated }
        let header = try VaultHeader.decode(headerData)
        let masterKey = try unlock(header)
        defer { masterKey.wipe() }

        // Dossier de destination, créé ici : il n'existait pas.
        let restricted: [FileAttributeKey: Any] = [.posixPermissions: 0o700]
        try fileManager.createDirectory(at: destination, withIntermediateDirectories: false, attributes: restricted)
        var succeeded = false
        defer { if !succeeded { try? fileManager.removeItem(at: destination) } }
        let marker = destination.appendingPathComponent(restoreMarkerName)
        fileManager.createFile(atPath: marker.path, contents: Data())
        fileManager.createFile(atPath: destination.appendingPathComponent(Vault.spotlightMarkerName).path, contents: Data())
        try fileManager.createDirectory(
            at: destination.appendingPathComponent(Vault.objectsName, isDirectory: true),
            withIntermediateDirectories: false, attributes: restricted
        )

        let extractor = ArchiveExtractor(destination: destination)
        defer { extractor.closeCurrent() }
        try FileCipher.decrypt(
            from: source, to: extractor,
            key: try masterKey.backupKey(),
            associatedData: associatedData(headerData: headerData)
        )
        try extractor.finish()
        try FileSystem.writeAtomically(headerData, to: destination.appendingPathComponent(Vault.headerName))

        // Vérification complète avant de déclarer la restauration réussie.
        let restored = try Vault.open(at: destination, masterKey: masterKey.copy())
        defer { restored.lock() }
        let report = try restored.check()
        guard report.isHealthy, Set(restored.items.map(\.id)) == extractor.objectIDs else {
            throw LockError.invalidFormat("sauvegarde incomplète ou incohérente")
        }
        try fileManager.removeItem(at: marker)
        succeeded = true
    }

    static func associatedData(headerData: Data) -> Data {
        var ad = Data("LOCK-BACKUP".utf8)
        ad.appendLengthPrefixed(headerData)
        return ad
    }

    static func isValidEntryName(_ name: String) -> Bool {
        if name == Vault.indexName { return true }
        let prefix = Vault.objectsName + "/"
        guard name.hasPrefix(prefix), name.hasSuffix(".enc") else { return false }
        let id = name.dropFirst(prefix.count).dropLast(4)
        return id.count == 64 && id.allSatisfy { ("0"..."9").contains($0) || ("a"..."f").contains($0) }
    }
}

// MARK: - Lecture de l'archive (sauvegarde)

/// Source qui produit l'archive à la volée, en ouvrant chaque fichier
/// seulement quand vient son tour.
final class ArchiveSource: ByteSource {
    struct Entry {
        let name: String
        let url: URL
    }

    private var pending: [Entry]
    private var buffer = Data()
    private var bufferOffset = 0
    private var current: (descriptor: Int32, remaining: UInt64)?
    private var finished = false

    init(entries: [Entry]) { pending = entries }

    func read(into output: UnsafeMutableRawBufferPointer) throws -> Int {
        var total = 0
        while total < output.count {
            // 1. Ce qui reste d'un en-tête d'entrée.
            if bufferOffset < buffer.count {
                let length = min(output.count - total, buffer.count - bufferOffset)
                buffer.withUnsafeBytes { bytes in
                    output.baseAddress!.advanced(by: total).copyMemory(from: bytes.baseAddress! + bufferOffset, byteCount: length)
                }
                bufferOffset += length
                total += length
                continue
            }
            // 2. Le contenu du fichier en cours.
            if let file = current {
                if file.remaining == 0 {
                    Darwin_close(file.descriptor)
                    current = nil
                    continue
                }
                let wanted = Int(min(UInt64(output.count - total), file.remaining))
                let slice = UnsafeMutableRawBufferPointer(rebasing: output[total..<(total + wanted)])
                let read = try FileDescriptorSource(descriptor: file.descriptor).read(into: slice)
                guard read == wanted else { throw LockError.io(EIO) } // fichier modifié pendant la lecture
                current = (file.descriptor, file.remaining - UInt64(read))
                total += read
                continue
            }
            // 3. Entrée suivante, ou fin de l'archive.
            if finished { break }
            if pending.isEmpty {
                buffer = Data([VaultBackup.EntryType.end.rawValue])
                bufferOffset = 0
                finished = true
                continue
            }
            let entry = pending.removeFirst()
            let descriptor = open(entry.url.path, O_RDONLY | O_CLOEXEC)
            guard descriptor >= 0 else {
                if errno == ENOENT { throw VaultError.itemMissing(entry.name) }
                throw LockError.io(errno)
            }
            var info = stat()
            guard fstat(descriptor, &info) == 0, info.st_size >= 0 else {
                Darwin_close(descriptor)
                throw LockError.io(errno)
            }
            let name = Data(entry.name.utf8)
            var header = Data([VaultBackup.EntryType.file.rawValue])
            header.appendUInt32(UInt32(name.count))
            header.append(name)
            header.appendUInt64(UInt64(info.st_size))
            buffer = header
            bufferOffset = 0
            current = (descriptor, UInt64(info.st_size))
        }
        return total
    }

    func close() {
        if let file = current { Darwin_close(file.descriptor) }
        current = nil
    }
}

// MARK: - Écriture de l'archive (restauration)

/// Destination qui analyse l'archive déchiffrée au fil de l'eau et écrit
/// chaque fichier dans le dossier restauré. Les morceaux reçus peuvent
/// couper un en-tête d'entrée n'importe où.
final class ArchiveExtractor: ByteSink {
    private enum State {
        case type
        case nameLength
        case name(length: Int)
        case dataLength(name: String)
        case data(remaining: UInt64)
        case done
    }

    private let destination: URL
    private var state: State = .type
    private var pending = Data()
    private var currentDescriptor: Int32?
    private var seenNames = Set<String>()
    private(set) var objectIDs = Set<String>()

    init(destination: URL) { self.destination = destination }

    func write(_ bytes: UnsafeRawBufferPointer) throws {
        var offset = 0
        while offset < bytes.count {
            switch state {
            case .done:
                throw LockError.trailingData
            case .data(let remaining):
                let length = Int(min(UInt64(bytes.count - offset), remaining))
                try FileDescriptorSink(descriptor: currentDescriptor!)
                    .write(UnsafeRawBufferPointer(rebasing: bytes[offset..<(offset + length)]))
                offset += length
                let left = remaining - UInt64(length)
                if left == 0 { try closeCurrentFile() ; state = .type } else { state = .data(remaining: left) }
            default:
                let needed = bytesNeeded()
                let length = min(needed - pending.count, bytes.count - offset)
                pending.append(contentsOf: UnsafeRawBufferPointer(rebasing: bytes[offset..<(offset + length)]))
                offset += length
                if pending.count == needed { try advance() }
            }
        }
    }

    /// Doit être appelé une fois le flux entièrement déchiffré.
    func finish() throws {
        guard case .done = state else { throw LockError.truncated }
        guard seenNames.contains(Vault.indexName) else { throw LockError.invalidFormat("index absent de la sauvegarde") }
    }

    func closeCurrent() {
        if let descriptor = currentDescriptor { Darwin_close(descriptor) }
        currentDescriptor = nil
    }

    private func bytesNeeded() -> Int {
        switch state {
        case .type: return 1
        case .nameLength: return 4
        case .name(let length): return length
        case .dataLength: return 8
        case .data, .done: return 0
        }
    }

    private func advance() throws {
        let value = pending
        pending = Data()
        switch state {
        case .type:
            switch VaultBackup.EntryType(rawValue: value[value.startIndex]) {
            case .end?: state = .done
            case .file?: state = .nameLength
            case nil: throw LockError.invalidFormat("type d'entrée inconnu")
            }
        case .nameLength:
            let length = Int(value.readUInt32(at: 0))
            guard length > 0, length <= 256 else { throw LockError.invalidFormat("nom d'entrée") }
            state = .name(length: length)
        case .name:
            guard let name = String(data: value, encoding: .utf8), VaultBackup.isValidEntryName(name),
                  seenNames.insert(name).inserted else {
                throw LockError.invalidFormat("nom d'entrée refusé")
            }
            state = .dataLength(name: name)
        case .dataLength(let name):
            let length = value.readUInt64(at: 0)
            if name == Vault.indexName, length > VaultBackup.maxIndexLength {
                throw LockError.invalidFormat("index trop volumineux")
            }
            let url = destination.appendingPathComponent(name)
            let descriptor = open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
            guard descriptor >= 0 else { throw LockError.io(errno) }
            currentDescriptor = descriptor
            if name != Vault.indexName {
                objectIDs.insert(String(name.dropFirst(Vault.objectsName.count + 1).dropLast(4)))
            }
            if length == 0 {
                try closeCurrentFile()
                state = .type
            } else {
                state = .data(remaining: length)
            }
        case .data, .done:
            break
        }
    }

    private func closeCurrentFile() throws {
        guard let descriptor = currentDescriptor else { return }
        currentDescriptor = nil
        #if canImport(Darwin)
        if fcntl(descriptor, F_FULLFSYNC) != 0 { fsync(descriptor) }
        #else
        fsync(descriptor)
        #endif
        Darwin_close(descriptor)
    }
}

// MARK: - Outils

/// `close` est masqué par des méthodes du même nom dans ces classes.
@inline(__always)
func Darwin_close(_ descriptor: Int32) {
    #if canImport(Darwin)
    _ = Darwin.close(descriptor)
    #else
    _ = Glibc.close(descriptor)
    #endif
}

extension Data {
    mutating func appendUInt32(_ value: UInt32) {
        for shift in stride(from: 0, to: 32, by: 8) {
            append(UInt8(truncatingIfNeeded: value >> UInt32(shift)))
        }
    }

    func readUInt32(at offset: Int) -> UInt32 {
        var value: UInt32 = 0
        for index in 0..<4 { value |= UInt32(self[startIndex + offset + index]) << UInt32(8 * index) }
        return value
    }

    func readUInt64(at offset: Int) -> UInt64 {
        var value: UInt64 = 0
        for index in 0..<8 { value |= UInt64(self[startIndex + offset + index]) << UInt64(8 * index) }
        return value
    }
}
