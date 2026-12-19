import Foundation

/// En-tête du coffre, stocké en clair (JSON). Il ne contient aucun secret :
/// la clé maître n'y figure que chiffrée (« enveloppée »), deux fois :
/// une copie déverrouillable par le mot de passe, une par la clé de récupération.
public struct VaultHeader: Codable, Equatable {
    public static let currentFormatVersion = 1
    public static let kdfAlgorithm = "argon2id13"
    static let vaultIDLength = 16

    public struct KDF: Codable, Equatable {
        public var algorithm: String
        public var parameters: Argon2idParameters
        public var salt: Data
    }

    public var formatVersion: Int
    public var vaultID: Data
    public var kdf: KDF
    /// nonce || clé maître chiffrée || tag, sous la clé dérivée du mot de passe.
    public var passwordSlot: Data
    /// nonce || clé maître chiffrée || tag, sous la clé dérivée de la clé de récupération.
    public var recoverySlot: Data

    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(self)
    }

    public static func decode(_ data: Data) throws -> VaultHeader {
        do {
            return try JSONDecoder().decode(VaultHeader.self, from: data)
        } catch {
            throw LockError.invalidFormat("en-tête illisible")
        }
    }

    /// Contrôles de forme, avant toute opération coûteuse.
    func validate() throws {
        guard formatVersion == Self.currentFormatVersion else {
            throw LockError.unsupportedVersion(formatVersion)
        }
        guard vaultID.count == Self.vaultIDLength else { throw LockError.invalidFormat("identifiant du coffre") }
        guard kdf.algorithm == Self.kdfAlgorithm else {
            throw LockError.unsupportedParameters("algorithme \(kdf.algorithm)")
        }
        guard kdf.salt.count == PasswordKDF.saltLength else { throw LockError.invalidFormat("sel") }
        try kdf.parameters.validate()
    }

    // MARK: - Données associées
    //
    // Chaque copie enveloppée de la clé maître est authentifiée avec une
    // sérialisation binaire déterministe des champs qui la concernent :
    // modifier la version, l'identifiant, l'algorithme, les paramètres ou le
    // sel fait échouer le déverrouillage. Le JSON n'est pas utilisé ici car sa
    // sérialisation n'est pas canonique.

    func passwordSlotAD() -> Data {
        var ad = commonAD(slot: "password")
        ad.appendLengthPrefixed(Data(kdf.algorithm.utf8))
        ad.appendUInt64(kdf.parameters.opsLimit)
        ad.appendUInt64(kdf.parameters.memLimitBytes)
        ad.appendLengthPrefixed(kdf.salt)
        return ad
    }

    func recoverySlotAD() -> Data {
        commonAD(slot: "recovery")
    }

    private func commonAD(slot: String) -> Data {
        var ad = Data("LOCK-HEADER".utf8)
        ad.appendUInt64(UInt64(formatVersion))
        ad.appendLengthPrefixed(vaultID)
        ad.appendLengthPrefixed(Data(slot.utf8))
        return ad
    }
}

/// Clé maître du coffre déverrouillé. Toutes les clés de travail en dérivent
/// par HKDF-SHA256, avec l'identifiant du coffre comme sel.
public final class MasterKey {
    static let length = 32
    let key: SecureBytes
    public let vaultID: Data

    init(key: SecureBytes, vaultID: Data) {
        precondition(key.count == Self.length)
        self.key = key
        self.vaultID = vaultID
    }

    /// Clé de l'index chiffré.
    public func indexKey() throws -> SecureBytes {
        try HKDF.deriveKey(inputKey: key, salt: vaultID, info: Data("lock/v1/index".utf8))
    }

    /// Clé propre à un fichier, à partir de son identifiant aléatoire.
    public func fileKey(fileID: Data) throws -> SecureBytes {
        guard fileID.count >= 16, fileID.count <= 64 else {
            throw LockError.unsupportedParameters("identifiant de fichier")
        }
        return try HKDF.deriveKey(inputKey: key, salt: vaultID, info: Data("lock/v1/file/".utf8) + fileID)
    }

    /// Données associées à utiliser pour chiffrer un fichier : elles lient le
    /// fichier à ce coffre et à cet identifiant.
    public func fileAssociatedData(fileID: Data) -> Data {
        var ad = Data("LOCK-FILE".utf8)
        ad.appendLengthPrefixed(vaultID)
        ad.appendLengthPrefixed(fileID)
        return ad
    }

    /// Nouvel identifiant de fichier aléatoire (32 octets).
    public static func newFileID() -> Data {
        Sodium.randomData(count: 32)
    }

    /// Clé du flux chiffré d'une sauvegarde du coffre entier.
    func backupKey() throws -> SecureBytes {
        try HKDF.deriveKey(inputKey: key, salt: vaultID, info: Data("lock/v1/backup".utf8))
    }

    /// Copie indépendante (l'original et la copie s'effacent séparément).
    func copy() -> MasterKey {
        let duplicate = SecureBytes(count: key.count)
        key.withUnsafeBytes { source in
            duplicate.withUnsafeMutableBytes { $0.baseAddress!.copyMemory(from: source.baseAddress!, byteCount: source.count) }
        }
        return MasterKey(key: duplicate, vaultID: vaultID)
    }

    /// Efface la clé maître immédiatement (verrouillage).
    public func wipe() {
        key.wipe()
    }
}

/// Création et déverrouillage du coffre.
public enum VaultKeyring {
    public struct Creation {
        public let header: VaultHeader
        public let masterKey: MasterKey
        /// À afficher une seule fois, puis à oublier.
        public let recoveryKey: RecoveryKey
    }

    public static func create(
        password: SecureBytes,
        parameters: Argon2idParameters = .recommended
    ) throws -> Creation {
        let vaultID = Sodium.randomData(count: VaultHeader.vaultIDLength)
        let masterKey = MasterKey(key: .random(count: MasterKey.length), vaultID: vaultID)
        let recoveryKey = RecoveryKey.generate()

        var header = VaultHeader(
            formatVersion: VaultHeader.currentFormatVersion,
            vaultID: vaultID,
            kdf: .init(
                algorithm: VaultHeader.kdfAlgorithm,
                parameters: parameters,
                salt: Sodium.randomData(count: PasswordKDF.saltLength)
            ),
            passwordSlot: Data(),
            recoverySlot: Data()
        )
        try header.validate()

        let passwordKEK = try PasswordKDF.deriveKey(password: password, salt: header.kdf.salt, parameters: parameters)
        header.passwordSlot = try AEAD.seal(masterKey.key, key: passwordKEK, associatedData: header.passwordSlotAD())

        let recoveryKEK = try recoveryKeyEncryptionKey(recoveryKey, vaultID: vaultID)
        header.recoverySlot = try AEAD.seal(masterKey.key, key: recoveryKEK, associatedData: header.recoverySlotAD())

        return Creation(header: header, masterKey: masterKey, recoveryKey: recoveryKey)
    }

    public static func unlock(header: VaultHeader, password: SecureBytes) throws -> MasterKey {
        try header.validate()
        let passwordKEK = try PasswordKDF.deriveKey(
            password: password, salt: header.kdf.salt, parameters: header.kdf.parameters
        )
        do {
            let key = try AEAD.open(header.passwordSlot, key: passwordKEK, associatedData: header.passwordSlotAD())
            guard key.count == MasterKey.length else { throw LockError.wrongPasswordOrTampered }
            return MasterKey(key: key, vaultID: header.vaultID)
        } catch LockError.authenticationFailed {
            throw LockError.wrongPasswordOrTampered
        }
    }

    public static func unlock(header: VaultHeader, recoveryKey: RecoveryKey) throws -> MasterKey {
        try header.validate()
        let recoveryKEK = try recoveryKeyEncryptionKey(recoveryKey, vaultID: header.vaultID)
        do {
            let key = try AEAD.open(header.recoverySlot, key: recoveryKEK, associatedData: header.recoverySlotAD())
            guard key.count == MasterKey.length else { throw LockError.wrongRecoveryKeyOrTampered }
            return MasterKey(key: key, vaultID: header.vaultID)
        } catch LockError.authenticationFailed {
            throw LockError.wrongRecoveryKeyOrTampered
        }
    }

    /// Nouveau mot de passe (et nouveau sel). La clé maître ne change pas,
    /// donc aucun fichier n'est rechiffré ; la clé de récupération reste valable.
    public static func changePassword(
        header: VaultHeader,
        masterKey: MasterKey,
        newPassword: SecureBytes,
        parameters: Argon2idParameters = .recommended
    ) throws -> VaultHeader {
        try header.validate()
        guard masterKey.vaultID == header.vaultID else {
            throw LockError.invalidFormat("clé maître d'un autre coffre")
        }
        var updated = header
        updated.kdf = .init(
            algorithm: VaultHeader.kdfAlgorithm,
            parameters: parameters,
            salt: Sodium.randomData(count: PasswordKDF.saltLength)
        )
        try updated.validate()
        let passwordKEK = try PasswordKDF.deriveKey(password: newPassword, salt: updated.kdf.salt, parameters: parameters)
        updated.passwordSlot = try AEAD.seal(masterKey.key, key: passwordKEK, associatedData: updated.passwordSlotAD())
        return updated
    }

    /// Nouvelle clé de récupération : seule la copie enveloppée correspondante
    /// change. Le mot de passe et les fichiers ne sont pas touchés.
    public static func replaceRecoveryKey(header: VaultHeader, masterKey: MasterKey) throws -> (VaultHeader, RecoveryKey) {
        try header.validate()
        guard masterKey.vaultID == header.vaultID else {
            throw LockError.invalidFormat("clé maître d'un autre coffre")
        }
        let recoveryKey = RecoveryKey.generate()
        var updated = header
        let recoveryKEK = try recoveryKeyEncryptionKey(recoveryKey, vaultID: header.vaultID)
        updated.recoverySlot = try AEAD.seal(masterKey.key, key: recoveryKEK, associatedData: updated.recoverySlotAD())
        return (updated, recoveryKey)
    }

    /// La clé de récupération a déjà 256 bits d'entropie : un HKDF suffit,
    /// Argon2id n'apporterait rien.
    static func recoveryKeyEncryptionKey(_ recoveryKey: RecoveryKey, vaultID: Data) throws -> SecureBytes {
        try HKDF.deriveKey(inputKey: recoveryKey.bytes, salt: vaultID, info: Data("lock/v1/recovery-kek".utf8))
    }
}

extension Data {
    mutating func appendUInt64(_ value: UInt64) {
        for shift in stride(from: 0, to: 64, by: 8) {
            append(UInt8(truncatingIfNeeded: value >> UInt64(shift)))
        }
    }

    mutating func appendLengthPrefixed(_ data: Data) {
        appendUInt64(UInt64(data.count))
        append(data)
    }
}
