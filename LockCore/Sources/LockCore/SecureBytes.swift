import Clibsodium
import Foundation

/// Tampon d'octets sensibles (clés, mots de passe, texte en clair).
///
/// La mémoire est allouée par `sodium_malloc` : verrouillée en RAM quand le
/// système l'autorise (pas d'écriture dans le fichier d'échange), entourée de
/// pages de garde, et effacée par `sodium_free` à la libération.
///
/// Limite : toute copie faite ailleurs (un `Data`, une `String` Swift) échappe
/// à cette protection. On garde donc les secrets dans ce type le plus longtemps
/// possible et on évite de les convertir.
public final class SecureBytes {
    private let pointer: UnsafeMutableRawPointer
    public let count: Int

    /// Tampon de `count` octets mis à zéro.
    public init(count: Int) {
        precondition(count >= 0, "taille négative")
        Sodium.ensureInitialized()
        // On alloue au moins un octet : libsodium refuse les pointeurs nuls.
        let allocation = Swift.max(count, 1)
        guard let pointer = sodium_malloc(allocation) else {
            fatalError("sodium_malloc a échoué (mémoire insuffisante)")
        }
        sodium_memzero(pointer, allocation)
        self.pointer = pointer
        self.count = count
    }

    /// Copie des octets fournis. L'original reste sous la responsabilité de l'appelant.
    public convenience init<Bytes: ContiguousBytes>(copying bytes: Bytes) {
        let length = bytes.withUnsafeBytes { $0.count }
        self.init(count: length)
        bytes.withUnsafeBytes { source in
            if let base = source.baseAddress, length > 0 {
                self.pointer.copyMemory(from: base, byteCount: length)
            }
        }
    }

    /// Copie le texte en UTF-8 après normalisation Unicode NFC, pour qu'un même
    /// mot de passe saisi de deux façons (« é » composé ou décomposé) donne les
    /// mêmes octets. La `String` d'origine ne peut pas être effacée.
    public convenience init(normalizedUTF8 string: String) {
        let normalized = string.precomposedStringWithCanonicalMapping
        var utf8 = Array(normalized.utf8)
        self.init(copying: utf8)
        utf8.withUnsafeMutableBytes { buffer in
            if let base = buffer.baseAddress { sodium_memzero(base, buffer.count) }
        }
    }

    /// Mot de passe normalisé en NFC, quelle que soit sa provenance (saisie au
    /// terminal en octets bruts, ou `String` de l'interface). Un mot de passe
    /// entièrement ASCII est recopié tel quel, sans passer par une `String`.
    /// Des octets qui ne sont pas de l'UTF-8 valide sont gardés tels quels.
    func normalizedPassword() -> SecureBytes {
        let isASCII = withUnsafeBytes { buffer in buffer.allSatisfy { $0 < 0x80 } }
        if isASCII { return SecureBytes(copying: UnsafeRawBufferPointer(start: pointer, count: count)) }
        let text = withUnsafeBytes { String(bytes: $0, encoding: .utf8) }
        guard let text else { return SecureBytes(copying: UnsafeRawBufferPointer(start: pointer, count: count)) }
        return SecureBytes(normalizedUTF8: text)
    }

    /// Octets aléatoires.
    public static func random(count: Int) -> SecureBytes {
        let bytes = SecureBytes(count: count)
        if count > 0 { randombytes_buf(bytes.pointer, count) }
        return bytes
    }

    deinit {
        sodium_free(pointer)
    }

    public func withUnsafeBytes<R>(_ body: (UnsafeRawBufferPointer) throws -> R) rethrows -> R {
        try body(UnsafeRawBufferPointer(start: pointer, count: count))
    }

    public func withUnsafeMutableBytes<R>(_ body: (UnsafeMutableRawBufferPointer) throws -> R) rethrows -> R {
        try body(UnsafeMutableRawBufferPointer(start: pointer, count: count))
    }

    /// Pointeurs typés pour les appels C (jamais nuls, même si `count == 0`).
    var bytes: UnsafeMutablePointer<UInt8> { pointer.assumingMemoryBound(to: UInt8.self) }
    var chars: UnsafePointer<CChar> { UnsafeRawPointer(pointer).assumingMemoryBound(to: CChar.self) }

    /// Met le tampon à zéro immédiatement, sans attendre sa libération.
    public func wipe() {
        sodium_memzero(pointer, Swift.max(count, 1))
    }

    /// Comparaison en temps constant.
    public func constantTimeEquals(_ other: SecureBytes) -> Bool {
        guard count == other.count else { return false }
        if count == 0 { return true }
        return sodium_memcmp(pointer, other.pointer, count) == 0
    }

    /// Copie dans un `Data`, à réserver aux tests et aux données non secrètes.
    func unprotectedData() -> Data {
        Data(bytes: pointer, count: count)
    }
}
