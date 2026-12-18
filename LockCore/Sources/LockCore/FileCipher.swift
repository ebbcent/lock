import Clibsodium
import Foundation

/// Chiffrement d'un fichier entier par blocs, avec
/// `crypto_secretstream_xchacha20poly1305` de libsodium.
///
/// Format :
///
///     "LOCKOBJ" 0x01            8 octets   (magie + version)
///     taille de bloc            4 octets   (UInt32 petit-boutiste)
///     en-tête secretstream     24 octets
///     blocs chiffrés            chacun = taille de bloc + 17 octets, le dernier plus court
///
/// Chaque bloc est authentifié avec, en données associées, le préambule
/// (magie + taille de bloc) et les données associées de l'appelant (par
/// exemple identifiant du coffre + identifiant du fichier, pour qu'un fichier
/// ne puisse pas être substitué à un autre). Le dernier bloc porte l'étiquette
/// FINAL : une troncature, une permutation de blocs ou un ajout en fin de
/// fichier sont détectés.
///
/// Attention : en déchiffrement, les blocs déjà vérifiés sont écrits dans la
/// destination avant que la fin du fichier soit atteinte. Si une erreur est
/// levée, l'appelant doit jeter tout ce qui a été écrit.
public enum FileCipher {
    public static let defaultChunkSize = 64 * 1024
    static let minChunkSize = 1024
    static let maxChunkSize = 16 * 1024 * 1024

    static let magic = Data("LOCKOBJ".utf8) + Data([0x01])
    static let preambleLength = 8 + 4
    static let headerLength = Int(crypto_secretstream_xchacha20poly1305_headerbytes())
    static let overhead = Int(crypto_secretstream_xchacha20poly1305_abytes())
    static let keyLength = Int(crypto_secretstream_xchacha20poly1305_keybytes())
    static let tagMessage = crypto_secretstream_xchacha20poly1305_tag_message()
    static let tagFinal = crypto_secretstream_xchacha20poly1305_tag_final()

    public static func encrypt(
        from source: ByteSource,
        to sink: ByteSink,
        key: SecureBytes,
        associatedData: Data,
        chunkSize: Int = defaultChunkSize
    ) throws {
        Sodium.ensureInitialized()
        guard key.count == keyLength else { throw LockError.unsupportedParameters("taille de clé") }
        guard (minChunkSize...maxChunkSize).contains(chunkSize) else {
            throw LockError.unsupportedParameters("taille de bloc \(chunkSize)")
        }

        let preamble = makePreamble(chunkSize: chunkSize)
        let chunkAD = preamble + associatedData

        // L'état contient une clé dérivée : on le garde en mémoire protégée.
        let state = SecureBytes(count: crypto_secretstream_xchacha20poly1305_statebytes())
        let statePointer = UnsafeMutableRawPointer(state.bytes)
            .assumingMemoryBound(to: crypto_secretstream_xchacha20poly1305_state.self)

        var header = Data(count: headerLength)
        let initStatus = header.withUnsafeMutableBytes { headerBuffer in
            crypto_secretstream_xchacha20poly1305_init_push(
                statePointer,
                headerBuffer.bindMemory(to: UInt8.self).baseAddress!,
                UnsafePointer(key.bytes)
            )
        }
        guard initStatus == 0 else { throw LockError.unsupportedParameters("init_push") }

        try write(preamble, to: sink)
        try write(header, to: sink)

        let plaintext = SecureBytes(count: chunkSize)
        var ciphertext = Data(count: chunkSize + overhead)

        while true {
            let readCount = try plaintext.withUnsafeMutableBytes { try source.read(into: $0) }
            let isLast = readCount < chunkSize
            let tag = isLast ? tagFinal : tagMessage
            var cipherLength: UInt64 = 0
            let status = ciphertext.withUnsafeMutableBytes { output in
                withNonNullBytes(chunkAD) { adPointer, adLength in
                    crypto_secretstream_xchacha20poly1305_push(
                        statePointer,
                        output.bindMemory(to: UInt8.self).baseAddress!, &cipherLength,
                        UnsafePointer(plaintext.bytes), UInt64(readCount),
                        adPointer, UInt64(adLength),
                        tag
                    )
                }
            }
            guard status == 0 else { throw LockError.unsupportedParameters("push") }
            try ciphertext.withUnsafeBytes { buffer in
                try sink.write(UnsafeRawBufferPointer(rebasing: buffer[0..<Int(cipherLength)]))
            }
            if isLast { break }
        }
        plaintext.wipe()
    }

    public static func decrypt(
        from source: ByteSource,
        to sink: ByteSink,
        key: SecureBytes,
        associatedData: Data
    ) throws {
        Sodium.ensureInitialized()
        guard key.count == keyLength else { throw LockError.unsupportedParameters("taille de clé") }

        // Préambule : magie, version, taille de bloc.
        var preamble = Data(count: preambleLength)
        let preambleRead = try preamble.withUnsafeMutableBytes { try source.read(into: $0) }
        guard preambleRead == preambleLength else { throw LockError.truncated }
        guard preamble.prefix(7) == magic.prefix(7) else {
            throw LockError.invalidFormat("signature absente")
        }
        guard preamble[preamble.startIndex + 7] == magic.last! else {
            throw LockError.unsupportedVersion(Int(preamble[preamble.startIndex + 7]))
        }
        var chunkSize = 0
        for (index, byte) in preamble.suffix(4).enumerated() {
            chunkSize |= Int(byte) << (8 * index)
        }
        guard (minChunkSize...maxChunkSize).contains(chunkSize) else {
            throw LockError.invalidFormat("taille de bloc \(chunkSize)")
        }
        let chunkAD = preamble + associatedData

        var header = Data(count: headerLength)
        let headerRead = try header.withUnsafeMutableBytes { try source.read(into: $0) }
        guard headerRead == headerLength else { throw LockError.truncated }

        let state = SecureBytes(count: crypto_secretstream_xchacha20poly1305_statebytes())
        let statePointer = UnsafeMutableRawPointer(state.bytes)
            .assumingMemoryBound(to: crypto_secretstream_xchacha20poly1305_state.self)
        let initStatus = withNonNullBytes(header) { headerPointer, _ in
            crypto_secretstream_xchacha20poly1305_init_pull(statePointer, headerPointer, UnsafePointer(key.bytes))
        }
        guard initStatus == 0 else { throw LockError.authenticationFailed }

        var ciphertext = Data(count: chunkSize + overhead)
        let plaintext = SecureBytes(count: chunkSize)
        defer { plaintext.wipe() }

        while true {
            let readCount = try ciphertext.withUnsafeMutableBytes { try source.read(into: $0) }
            if readCount == 0 { throw LockError.truncated }       // pas de bloc FINAL
            guard readCount >= overhead else { throw LockError.truncated }

            var plainLength: UInt64 = 0
            var tag: UInt8 = 0
            let status = withNonNullBytes(ciphertext.prefix(readCount)) { cPointer, cLength in
                withNonNullBytes(chunkAD) { adPointer, adLength in
                    crypto_secretstream_xchacha20poly1305_pull(
                        statePointer,
                        plaintext.bytes, &plainLength, &tag,
                        cPointer, UInt64(cLength),
                        adPointer, UInt64(adLength)
                    )
                }
            }
            guard status == 0 else { throw LockError.authenticationFailed }

            if tag == tagFinal {
                try plaintext.withUnsafeBytes { buffer in
                    try sink.write(UnsafeRawBufferPointer(rebasing: buffer[0..<Int(plainLength)]))
                }
                // Rien ne doit suivre le bloc final.
                var probe: UInt8 = 0
                let extra = try withUnsafeMutableBytes(of: &probe) { try source.read(into: $0) }
                guard extra == 0 else { throw LockError.trailingData }
                return
            }
            guard tag == tagMessage else { throw LockError.invalidFormat("étiquette de bloc \(tag)") }
            // Un bloc intermédiaire est toujours plein ; sinon le flux a été coupé.
            guard readCount == chunkSize + overhead else { throw LockError.truncated }
            try plaintext.withUnsafeBytes { buffer in
                try sink.write(UnsafeRawBufferPointer(rebasing: buffer[0..<Int(plainLength)]))
            }
        }
    }

    // MARK: - Utilitaires

    static func makePreamble(chunkSize: Int) -> Data {
        var preamble = magic
        let size = UInt32(chunkSize)
        for shift in stride(from: 0, to: 32, by: 8) {
            preamble.append(UInt8(truncatingIfNeeded: size >> UInt32(shift)))
        }
        return preamble
    }

    private static func write(_ data: Data, to sink: ByteSink) throws {
        try data.withUnsafeBytes { try sink.write($0) }
    }
}
