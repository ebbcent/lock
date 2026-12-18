import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// Source d'octets. `read` remplit le tampon autant que possible et ne renvoie
/// moins que sa taille qu'en fin de flux.
public protocol ByteSource: AnyObject {
    func read(into buffer: UnsafeMutableRawBufferPointer) throws -> Int
}

/// Destination d'octets.
public protocol ByteSink: AnyObject {
    func write(_ bytes: UnsafeRawBufferPointer) throws
}

/// Source en mémoire. À réserver aux données chiffrées ou aux tests :
/// un `Data` ne peut pas être effacé de façon fiable.
public final class DataSource: ByteSource {
    private let data: Data
    private var offset = 0

    public init(_ data: Data) { self.data = data }

    public func read(into buffer: UnsafeMutableRawBufferPointer) throws -> Int {
        let length = Swift.min(buffer.count, data.count - offset)
        guard length > 0 else { return 0 }
        data.withUnsafeBytes { source in
            buffer.baseAddress!.copyMemory(from: source.baseAddress! + offset, byteCount: length)
        }
        offset += length
        return length
    }
}

/// Destination en mémoire. Même réserve que `DataSource`.
public final class DataSink: ByteSink {
    public private(set) var data = Data()

    public init() {}

    public func write(_ bytes: UnsafeRawBufferPointer) throws {
        data.append(contentsOf: bytes)
    }
}

/// Lecture directe sur un descripteur de fichier (appel système `read`),
/// sans passer par un `Data` intermédiaire. Ne ferme pas le descripteur.
public final class FileDescriptorSource: ByteSource {
    private let descriptor: Int32

    public init(descriptor: Int32) { self.descriptor = descriptor }

    public func read(into buffer: UnsafeMutableRawBufferPointer) throws -> Int {
        var total = 0
        while total < buffer.count {
            let result = systemRead(descriptor, buffer.baseAddress! + total, buffer.count - total)
            if result > 0 {
                total += result
            } else if result == 0 {
                break
            } else if errno != EINTR {
                throw LockError.io(errno)
            }
        }
        return total
    }
}

/// Écriture directe sur un descripteur de fichier. Ne ferme pas le descripteur.
public final class FileDescriptorSink: ByteSink {
    private let descriptor: Int32

    public init(descriptor: Int32) { self.descriptor = descriptor }

    public func write(_ bytes: UnsafeRawBufferPointer) throws {
        var written = 0
        while written < bytes.count {
            let result = systemWrite(descriptor, bytes.baseAddress! + written, bytes.count - written)
            if result >= 0 {
                written += result
            } else if errno != EINTR {
                throw LockError.io(errno)
            }
        }
    }
}

private func systemRead(_ fd: Int32, _ pointer: UnsafeMutableRawPointer, _ count: Int) -> Int {
    #if canImport(Darwin)
    return Darwin.read(fd, pointer, count)
    #else
    return Glibc.read(fd, pointer, count)
    #endif
}

private func systemWrite(_ fd: Int32, _ pointer: UnsafeRawPointer, _ count: Int) -> Int {
    #if canImport(Darwin)
    return Darwin.write(fd, pointer, count)
    #else
    return Glibc.write(fd, pointer, count)
    #endif
}

/// Source qui lit un tampon protégé.
public final class SecureBytesSource: ByteSource {
    private let bytes: SecureBytes
    private var offset = 0

    public init(_ bytes: SecureBytes) { self.bytes = bytes }

    public func read(into buffer: UnsafeMutableRawBufferPointer) throws -> Int {
        let length = Swift.min(buffer.count, bytes.count - offset)
        guard length > 0 else { return 0 }
        bytes.withUnsafeBytes { source in
            buffer.baseAddress!.copyMemory(from: source.baseAddress! + offset, byteCount: length)
        }
        offset += length
        return length
    }
}

/// Destination de taille fixe, en mémoire protégée.
public final class SecureBytesSink: ByteSink {
    public let bytes: SecureBytes
    public private(set) var count = 0

    public init(capacity: Int) { bytes = SecureBytes(count: capacity) }

    public func write(_ data: UnsafeRawBufferPointer) throws {
        guard count + data.count <= bytes.count else { throw VaultError.itemTooLarge }
        if let base = data.baseAddress, data.count > 0 {
            let offset = count
            bytes.withUnsafeMutableBytes { $0.baseAddress!.advanced(by: offset).copyMemory(from: base, byteCount: data.count) }
        }
        count += data.count
    }
}
