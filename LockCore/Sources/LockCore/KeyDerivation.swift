import Clibsodium
import Foundation

/// Paramètres Argon2id, stockés en clair dans l'en-tête du coffre.
///
/// libsodium fixe le parallélisme à 1 voie : seuls le nombre de passes
/// (`opsLimit`) et la mémoire (`memLimitBytes`) sont réglables.
public struct Argon2idParameters: Codable, Equatable {
    public var opsLimit: UInt64
    public var memLimitBytes: UInt64

    public init(opsLimit: UInt64, memLimitBytes: UInt64) {
        self.opsLimit = opsLimit
        self.memLimitBytes = memLimitBytes
    }

    /// Valeurs « sensibles » de libsodium : 4 passes, 1 Gio.
    /// À recalibrer sur la machine cible (objectif : environ 1 seconde).
    public static let recommended = Argon2idParameters(opsLimit: 4, memLimitBytes: 1 << 30)

    /// Bornes acceptées à la lecture d'un en-tête. Le plafond évite qu'un en-tête
    /// forgé fasse allouer une quantité de mémoire absurde.
    static let maxOpsLimit: UInt64 = 64
    static let maxMemLimitBytes: UInt64 = 4 << 30

    /// Mesure la durée d'une dérivation avec ces paramètres sur la machine
    /// courante (mot de passe et sel fictifs), pour calibrer le coffre.
    public func measure() throws -> TimeInterval {
        let start = Date()
        _ = try PasswordKDF.deriveKey(
            password: SecureBytes(normalizedUTF8: "mesure-fictive"),
            salt: Sodium.randomData(count: PasswordKDF.saltLength),
            parameters: self
        )
        return Date().timeIntervalSince(start)
    }

    func validate() throws {
        let minOps = UInt64(crypto_pwhash_argon2id_opslimit_min())
        let minMem = UInt64(crypto_pwhash_argon2id_memlimit_min())
        guard opsLimit >= minOps, opsLimit <= Self.maxOpsLimit else {
            throw LockError.unsupportedParameters("opsLimit = \(opsLimit)")
        }
        guard memLimitBytes >= minMem, memLimitBytes <= Self.maxMemLimitBytes else {
            throw LockError.unsupportedParameters("memLimit = \(memLimitBytes)")
        }
    }
}

/// Dérivation d'une clé depuis un mot de passe (Argon2id, version 1.3).
enum PasswordKDF {
    static let saltLength = Int(crypto_pwhash_argon2id_saltbytes())

    static func deriveKey(
        password: SecureBytes,
        salt: Data,
        parameters: Argon2idParameters,
        length: Int = 32
    ) throws -> SecureBytes {
        try parameters.validate()
        let normalized = password.normalizedPassword()
        return try deriveKeyUnchecked(password: normalized, salt: salt, parameters: parameters, length: length)
    }

    /// Sans contrôle des bornes : utilisé par les tests de vecteurs connus,
    /// dont certains paramètres sortent volontairement des bornes de production.
    static func deriveKeyUnchecked(
        password: SecureBytes,
        salt: Data,
        parameters: Argon2idParameters,
        length: Int
    ) throws -> SecureBytes {
        Sodium.ensureInitialized()
        guard salt.count == saltLength else {
            throw LockError.unsupportedParameters("sel de \(salt.count) octets")
        }
        guard let memLimit = Int(exactly: parameters.memLimitBytes) else {
            throw LockError.unsupportedParameters("memLimit")
        }
        let output = SecureBytes(count: length)
        let status = withNonNullBytes(salt) { saltPointer, _ in
            crypto_pwhash_argon2id(
                output.bytes, UInt64(length),
                password.chars, UInt64(password.count),
                saltPointer,
                parameters.opsLimit, memLimit,
                crypto_pwhash_argon2id_alg_argon2id13()
            )
        }
        guard status == 0 else { throw LockError.keyDerivationFailed }
        return output
    }
}

/// HKDF-SHA256 (RFC 5869), implémenté par libsodium.
enum HKDF {
    static let prkLength = Int(crypto_kdf_hkdf_sha256_keybytes())
    static let maxOutputLength = Int(crypto_kdf_hkdf_sha256_bytes_max())

    static func extract(salt: Data, inputKey: SecureBytes) throws -> SecureBytes {
        Sodium.ensureInitialized()
        let prk = SecureBytes(count: prkLength)
        let status = withNonNullBytes(salt) { saltPointer, saltLength in
            crypto_kdf_hkdf_sha256_extract(
                prk.bytes, saltPointer, saltLength,
                UnsafePointer(inputKey.bytes), inputKey.count
            )
        }
        guard status == 0 else { throw LockError.keyDerivationFailed }
        return prk
    }

    static func expand(prk: SecureBytes, info: Data, length: Int) throws -> SecureBytes {
        Sodium.ensureInitialized()
        guard length > 0, length <= maxOutputLength, prk.count == prkLength else {
            throw LockError.unsupportedParameters("longueur HKDF \(length)")
        }
        let output = SecureBytes(count: length)
        let status = withNonNullBytes(info) { infoPointer, infoLength in
            infoPointer.withMemoryRebound(to: CChar.self, capacity: Swift.max(infoLength, 1)) { contextPointer in
                crypto_kdf_hkdf_sha256_expand(
                    output.bytes, length,
                    contextPointer, infoLength,
                    UnsafePointer(prk.bytes)
                )
            }
        }
        guard status == 0 else { throw LockError.keyDerivationFailed }
        return output
    }

    /// Extract puis expand.
    static func deriveKey(inputKey: SecureBytes, salt: Data, info: Data, length: Int = 32) throws -> SecureBytes {
        let prk = try extract(salt: salt, inputKey: inputKey)
        return try expand(prk: prk, info: info, length: length)
    }
}
