import Clibsodium
import Foundation

/// Point d'entrée unique vers libsodium : initialisation et aléa.
enum Sodium {
    /// `sodium_init` est idempotent et sûr en concurrence ; la propriété statique
    /// garantit en plus qu'il n'est appelé qu'une fois.
    private static let initResult: Int32 = sodium_init()

    static func ensureInitialized() {
        precondition(initResult >= 0, "libsodium n'a pas pu être initialisée")
    }

    /// Octets aléatoires issus du générateur du système (via libsodium).
    static func randomData(count: Int) -> Data {
        ensureInitialized()
        var data = Data(count: count)
        if count > 0 {
            data.withUnsafeMutableBytes { buffer in
                randombytes_buf(buffer.baseAddress!, count)
            }
        }
        return data
    }
}

/// Appelle `body` avec un pointeur jamais nul sur les octets de `data`
/// (un `Data` vide n'a pas d'adresse ; libsodium exige des pointeurs non nuls).
func withNonNullBytes<R>(
    _ data: Data,
    _ body: (UnsafePointer<UInt8>, Int) throws -> R
) rethrows -> R {
    if data.isEmpty {
        let placeholder: UInt8 = 0
        return try withUnsafePointer(to: placeholder) { try body($0, 0) }
    }
    return try data.withUnsafeBytes { raw in
        try body(raw.bindMemory(to: UInt8.self).baseAddress!, raw.count)
    }
}
