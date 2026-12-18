import Clibsodium
import Foundation

/// Clé de récupération : 32 octets aléatoires (256 bits), affichés une seule
/// fois à la création du coffre.
///
/// Affichage : base32 (alphabet RFC 4648, A–Z et 2–7) des 32 octets suivis de
/// 2 octets de contrôle (début d'un hachage BLAKE2b de la clé), en groupes de
/// 5 caractères. Le contrôle sert uniquement à repérer une faute de frappe ;
/// il n'apporte aucune sécurité.
public final class RecoveryKey {
    static let length = 32
    static let checksumLength = 2
    static let groupSize = 5

    let bytes: SecureBytes

    init(bytes: SecureBytes) {
        precondition(bytes.count == Self.length)
        self.bytes = bytes
    }

    static func generate() -> RecoveryKey {
        RecoveryKey(bytes: .random(count: length))
    }

    /// Lit une clé saisie : espaces, tirets et casse sont ignorés.
    public convenience init(parsing text: String) throws {
        let cleaned = text.uppercased().filter { !$0.isWhitespace && $0 != "-" }
        guard var decoded = Base32.decode(cleaned),
              decoded.count == Self.length + Self.checksumLength else {
            throw LockError.invalidRecoveryKey
        }
        defer { decoded.resetBytes(in: 0..<decoded.count) }
        let key = SecureBytes(copying: decoded.prefix(Self.length))
        guard Self.checksum(of: key) == decoded.suffix(Self.checksumLength) else {
            throw LockError.invalidRecoveryKey
        }
        self.init(bytes: key)
    }

    /// Texte à montrer une seule fois à l'utilisateur. Une `String` ne peut pas
    /// être effacée de la mémoire : l'interface doit la jeter dès que possible.
    public func displayString() -> String {
        var payload = bytes.unprotectedData() + Self.checksum(of: bytes)
        defer { payload.resetBytes(in: 0..<payload.count) }
        let encoded = Base32.encode(payload)
        var groups: [String] = []
        var index = encoded.startIndex
        while index < encoded.endIndex {
            let end = encoded.index(index, offsetBy: Self.groupSize, limitedBy: encoded.endIndex) ?? encoded.endIndex
            groups.append(String(encoded[index..<end]))
            index = end
        }
        return groups.joined(separator: "-")
    }

    private static func checksum(of key: SecureBytes) -> Data {
        var digest = Data(count: 16)
        digest.withUnsafeMutableBytes { output in
            _ = crypto_generichash(
                output.bindMemory(to: UInt8.self).baseAddress!, 16,
                UnsafePointer(key.bytes), UInt64(key.count),
                nil, 0
            )
        }
        return Data(digest.prefix(checksumLength))
    }
}

/// Base32 RFC 4648 sans remplissage (encodage, pas de cryptographie).
enum Base32 {
    static let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ234567")

    static func encode(_ data: Data) -> String {
        var output = ""
        var buffer: UInt32 = 0
        var bitCount = 0
        for byte in data {
            buffer = (buffer << 8) | UInt32(byte)
            bitCount += 8
            while bitCount >= 5 {
                bitCount -= 5
                output.append(alphabet[Int((buffer >> UInt32(bitCount)) & 0x1F)])
            }
        }
        if bitCount > 0 {
            output.append(alphabet[Int((buffer << UInt32(5 - bitCount)) & 0x1F)])
        }
        return output
    }

    static func decode(_ text: String) -> Data? {
        var output = Data()
        var buffer: UInt32 = 0
        var bitCount = 0
        for character in text {
            guard let value = alphabet.firstIndex(of: character) else { return nil }
            buffer = (buffer << 5) | UInt32(value)
            bitCount += 5
            if bitCount >= 8 {
                bitCount -= 8
                output.append(UInt8(truncatingIfNeeded: buffer >> UInt32(bitCount)))
            }
        }
        // Les bits restants (remplissage) doivent être nuls.
        if bitCount > 0, buffer & ((1 << UInt32(bitCount)) - 1) != 0 { return nil }
        return output
    }
}
