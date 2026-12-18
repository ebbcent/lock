import Foundation
@testable import LockCore

/// Toutes les données de test sont fictives et générées à l'exécution.
enum TestSupport {
    /// Paramètres Argon2id volontairement faibles, pour que les tests restent
    /// rapides. Ne jamais les utiliser pour un vrai coffre.
    static let fastParameters = Argon2idParameters(opsLimit: 1, memLimitBytes: 8 * 1024 * 1024)

    static func password(_ text: String = "mot-de-passe-fictif-de-test") -> SecureBytes {
        SecureBytes(normalizedUTF8: text)
    }

    static func randomData(_ count: Int) -> Data {
        Sodium.randomData(count: count)
    }

    static func encrypt(_ plaintext: Data, key: SecureBytes, ad: Data, chunkSize: Int = FileCipher.defaultChunkSize) throws -> Data {
        let sink = DataSink()
        try FileCipher.encrypt(from: DataSource(plaintext), to: sink, key: key, associatedData: ad, chunkSize: chunkSize)
        return sink.data
    }

    static func decrypt(_ ciphertext: Data, key: SecureBytes, ad: Data) throws -> Data {
        let sink = DataSink()
        try FileCipher.decrypt(from: DataSource(ciphertext), to: sink, key: key, associatedData: ad)
        return sink.data
    }
}

extension Data {
    init(hex: String) {
        let clean = hex.filter { !$0.isWhitespace }
        precondition(clean.count % 2 == 0, "hexadécimal de longueur impaire")
        var bytes = [UInt8]()
        bytes.reserveCapacity(clean.count / 2)
        var index = clean.startIndex
        while index < clean.endIndex {
            let next = clean.index(index, offsetBy: 2)
            bytes.append(UInt8(clean[index..<next], radix: 16)!)
            index = next
        }
        self.init(bytes)
    }

    var hex: String { map { String(format: "%02x", $0) }.joined() }

    /// Copie avec un bit inversé à la position donnée.
    func flippingBit(at index: Int) -> Data {
        var copy = self
        copy[copy.startIndex + index] ^= 0x01
        return copy
    }
}
