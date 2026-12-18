import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// Opérations sur le disque : écriture atomique, verrou, lecture.
enum FileSystem {
    /// Écrit un fichier de façon atomique : écriture dans un fichier temporaire
    /// du même dossier (permissions 0600), synchronisation sur le disque, puis
    /// renommage. Le contenu passé ici est toujours déjà chiffré : aucun
    /// fichier temporaire en clair n'est créé.
    static func writeAtomically(to destination: URL, _ body: (ByteSink) throws -> Void) throws {
        let directory = destination.deletingLastPathComponent()
        let temporary = directory.appendingPathComponent(".tmp-" + Sodium.randomData(count: 8).hexString)
        let descriptor = open(temporary.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw LockError.io(errno) }
        var committed = false
        defer {
            if !committed {
                close(descriptor)
                unlink(temporary.path)
            }
        }
        try body(FileDescriptorSink(descriptor: descriptor))
        try synchronize(descriptor)
        close(descriptor)
        committed = true
        guard rename(temporary.path, destination.path) == 0 else {
            let code = errno
            unlink(temporary.path)
            throw LockError.io(code)
        }
        synchronizeDirectory(directory)
    }

    static func writeAtomically(_ data: Data, to destination: URL) throws {
        try writeAtomically(to: destination) { sink in
            try data.withUnsafeBytes { try sink.write($0) }
        }
    }

    /// Crée un fichier qui ne doit pas exister (permissions 0600) et y écrit.
    /// En cas d'erreur, le fichier partiel est supprimé.
    static func writeNewFile(at url: URL, _ body: (ByteSink) throws -> Void) throws {
        let descriptor = open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else {
            if errno == EEXIST { throw VaultError.outputExists(url.path) }
            throw LockError.io(errno)
        }
        do {
            try body(FileDescriptorSink(descriptor: descriptor))
            try synchronize(descriptor)
            close(descriptor)
        } catch {
            close(descriptor)
            unlink(url.path)
            throw error
        }
    }

    static func readFile(at url: URL) throws -> Data {
        do {
            return try Data(contentsOf: url)
        } catch {
            throw LockError.io((error as NSError).code == NSFileReadNoSuchFileError ? ENOENT : EIO)
        }
    }

    /// Verrou exclusif sur un fichier (flock). Renvoie le descripteur à garder ouvert.
    static func acquireLock(at url: URL) throws -> Int32 {
        let descriptor = open(url.path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw LockError.io(errno) }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
            close(descriptor)
            throw VaultError.vaultBusy
        }
        return descriptor
    }

    static func releaseLock(_ descriptor: Int32) {
        flock(descriptor, LOCK_UN)
        close(descriptor)
    }

    /// Sur macOS, `fsync` ne garantit pas l'écriture physique : on demande
    /// `F_FULLFSYNC`, avec repli sur `fsync` si le système de fichiers le refuse.
    private static func synchronize(_ descriptor: Int32) throws {
        #if canImport(Darwin)
        if fcntl(descriptor, F_FULLFSYNC) == 0 { return }
        #endif
        guard fsync(descriptor) == 0 else { throw LockError.io(errno) }
    }

    private static func synchronizeDirectory(_ directory: URL) {
        let descriptor = open(directory.path, O_RDONLY | O_CLOEXEC)
        guard descriptor >= 0 else { return }
        fsync(descriptor)
        close(descriptor)
    }
}

/// Source qui compte les octets lus (taille du contenu ajouté).
final class CountingSource: ByteSource {
    private let base: ByteSource
    private(set) var count: Int64 = 0

    init(_ base: ByteSource) { self.base = base }

    func read(into buffer: UnsafeMutableRawBufferPointer) throws -> Int {
        let read = try base.read(into: buffer)
        count += Int64(read)
        return read
    }
}

/// Destination qui jette tout (vérification d'intégrité sans rien écrire).
final class DiscardingSink: ByteSink {
    func write(_ bytes: UnsafeRawBufferPointer) throws {}
}
