import Clibsodium
import Foundation

/// Chiffrement authentifié XChaCha20-Poly1305 (variante IETF) pour les petits
/// blocs : clé maître enveloppée, index du coffre.
///
/// Format d'une « boîte » : nonce (24 octets, aléatoire) || chiffré || tag (16 octets).
/// Le nonce de 192 bits rend négligeable le risque de collision d'un nonce
/// tiré au hasard, même pour un très grand nombre de messages.
public enum AEAD {
    public static let keyLength = Int(crypto_aead_xchacha20poly1305_ietf_keybytes())
    public static let nonceLength = Int(crypto_aead_xchacha20poly1305_ietf_npubbytes())
    public static let tagLength = Int(crypto_aead_xchacha20poly1305_ietf_abytes())

    public static func seal(_ plaintext: SecureBytes, key: SecureBytes, associatedData: Data) throws -> Data {
        let nonce = Sodium.randomData(count: nonceLength)
        return nonce + (try seal(plaintext, key: key, nonce: nonce, associatedData: associatedData))
    }

    /// Avec nonce imposé : réservé aux tests de vecteurs connus.
    /// Ne jamais appeler deux fois avec la même clé et le même nonce.
    static func seal(_ plaintext: SecureBytes, key: SecureBytes, nonce: Data, associatedData: Data) throws -> Data {
        Sodium.ensureInitialized()
        guard key.count == keyLength else { throw LockError.unsupportedParameters("taille de clé") }
        guard nonce.count == nonceLength else { throw LockError.unsupportedParameters("taille de nonce") }
        var ciphertext = Data(count: plaintext.count + tagLength)
        var ciphertextLength: UInt64 = 0
        let status = ciphertext.withUnsafeMutableBytes { output in
            withNonNullBytes(associatedData) { adPointer, adLength in
                withNonNullBytes(nonce) { noncePointer, _ in
                    crypto_aead_xchacha20poly1305_ietf_encrypt(
                        output.bindMemory(to: UInt8.self).baseAddress!, &ciphertextLength,
                        UnsafePointer(plaintext.bytes), UInt64(plaintext.count),
                        adPointer, UInt64(adLength),
                        nil, noncePointer, UnsafePointer(key.bytes)
                    )
                }
            }
        }
        guard status == 0, ciphertextLength == UInt64(ciphertext.count) else {
            throw LockError.authenticationFailed
        }
        return ciphertext
    }

    /// Ouvre une boîte produite par `seal`. Toute altération (nonce, chiffré,
    /// tag, données associées) ou une mauvaise clé lève `authenticationFailed`.
    public static func open(_ box: Data, key: SecureBytes, associatedData: Data) throws -> SecureBytes {
        Sodium.ensureInitialized()
        guard key.count == keyLength else { throw LockError.unsupportedParameters("taille de clé") }
        guard box.count >= nonceLength + tagLength else { throw LockError.authenticationFailed }
        let nonce = Data(box.prefix(nonceLength))
        let ciphertext = Data(box.dropFirst(nonceLength))
        let plaintext = SecureBytes(count: ciphertext.count - tagLength)
        var plaintextLength: UInt64 = 0
        let status = withNonNullBytes(ciphertext) { cPointer, cLength in
            withNonNullBytes(associatedData) { adPointer, adLength in
                withNonNullBytes(nonce) { noncePointer, _ in
                    crypto_aead_xchacha20poly1305_ietf_decrypt(
                        plaintext.bytes, &plaintextLength,
                        nil,
                        cPointer, UInt64(cLength),
                        adPointer, UInt64(adLength),
                        noncePointer, UnsafePointer(key.bytes)
                    )
                }
            }
        }
        guard status == 0, plaintextLength == UInt64(plaintext.count) else {
            plaintext.wipe()
            throw LockError.authenticationFailed
        }
        return plaintext
    }
}
