import XCTest
@testable import LockCore

final class FileCipherTests: XCTestCase {
    let chunk = 1024   // petite taille de bloc pour exercer de nombreux blocs
    let overhead = FileCipher.overhead
    var prefixLength: Int { FileCipher.preambleLength + FileCipher.headerLength }

    func makeKey() -> SecureBytes { .random(count: FileCipher.keyLength) }
    let ad = Data("coffre-fictif/fichier-fictif".utf8)

    func testRoundTripVariousSizes() throws {
        for size in [0, 1, chunk - 1, chunk, chunk + 1, 3 * chunk, 3 * chunk + 123] {
            let key = makeKey()
            let plaintext = TestSupport.randomData(size)
            let encrypted = try TestSupport.encrypt(plaintext, key: key, ad: ad, chunkSize: chunk)
            XCTAssertEqual(try TestSupport.decrypt(encrypted, key: key, ad: ad), plaintext, "taille \(size)")
        }
    }

    func testRoundTripDefaultChunkSizeLargeFile() throws {
        let key = makeKey()
        let plaintext = TestSupport.randomData(3 * FileCipher.defaultChunkSize + 777)
        let encrypted = try TestSupport.encrypt(plaintext, key: key, ad: ad)
        XCTAssertEqual(try TestSupport.decrypt(encrypted, key: key, ad: ad), plaintext)
    }

    func testSamePlaintextEncryptsDifferently() throws {
        let key = makeKey()
        let plaintext = TestSupport.randomData(100)
        let first = try TestSupport.encrypt(plaintext, key: key, ad: ad, chunkSize: chunk)
        let second = try TestSupport.encrypt(plaintext, key: key, ad: ad, chunkSize: chunk)
        XCTAssertNotEqual(first, second)
    }

    func testWrongKeyIsRejected() throws {
        let encrypted = try TestSupport.encrypt(TestSupport.randomData(50), key: makeKey(), ad: ad, chunkSize: chunk)
        XCTAssertThrowsError(try TestSupport.decrypt(encrypted, key: makeKey(), ad: ad)) {
            XCTAssertEqual($0 as? LockError, .authenticationFailed)
        }
    }

    func testSubstitutedFileIsRejected() throws {
        // Un fichier chiffré pour un autre identifiant ne doit pas être accepté.
        let key = makeKey()
        let encrypted = try TestSupport.encrypt(TestSupport.randomData(50), key: key, ad: ad, chunkSize: chunk)
        XCTAssertThrowsError(try TestSupport.decrypt(encrypted, key: key, ad: Data("autre-fichier".utf8))) {
            XCTAssertEqual($0 as? LockError, .authenticationFailed)
        }
    }

    func testAlteredBytesAreRejectedEverywhere() throws {
        let key = makeKey()
        let encrypted = try TestSupport.encrypt(TestSupport.randomData(2 * chunk + 10), key: key, ad: ad, chunkSize: chunk)
        // Toute la zone en-tête, puis un échantillon dans chaque bloc (début, milieu, tag).
        var positions = Array(0..<prefixLength)
        let firstChunk = prefixLength
        let secondChunk = firstChunk + chunk + overhead
        let lastChunk = secondChunk + chunk + overhead
        for start in [firstChunk, secondChunk, lastChunk] {
            positions += [start, start + 1, start + 5]
        }
        positions += [secondChunk - 1, lastChunk - 1, encrypted.count - 1]
        for index in positions {
            XCTAssertThrowsError(try TestSupport.decrypt(encrypted.flippingBit(at: index), key: key, ad: ad), "octet \(index)")
        }
    }

    func testTruncationIsRejected() throws {
        let key = makeKey()
        let encrypted = try TestSupport.encrypt(TestSupport.randomData(2 * chunk + 10), key: key, ad: ad, chunkSize: chunk)
        let lastChunkStart = prefixLength + 2 * (chunk + overhead)
        // Suppression exacte du dernier bloc : tous les blocs restants sont valides,
        // mais le bloc FINAL manque.
        XCTAssertThrowsError(try TestSupport.decrypt(encrypted.prefix(lastChunkStart), key: key, ad: ad)) {
            XCTAssertEqual($0 as? LockError, .truncated)
        }
        for cut in [1, 5, overhead, encrypted.count - prefixLength, encrypted.count - 3] {
            XCTAssertThrowsError(try TestSupport.decrypt(encrypted.dropLast(cut), key: key, ad: ad), "coupe \(cut)")
        }
        XCTAssertThrowsError(try TestSupport.decrypt(Data(), key: key, ad: ad)) {
            XCTAssertEqual($0 as? LockError, .truncated)
        }
    }

    func testTrailingDataIsRejected() throws {
        // Les octets ajoutés sont lus avec le dernier bloc, qui échoue alors à
        // l'authentification : le refus est signalé comme une altération.
        // (L'erreur `.trailingData` ne couvre que le cas d'un bloc final plein
        // suivi de données, que notre chiffreur ne produit jamais.)
        let key = makeKey()
        for size in [100, chunk, 2 * chunk + 5] {
            let encrypted = try TestSupport.encrypt(TestSupport.randomData(size), key: key, ad: ad, chunkSize: chunk)
            for junk in [Data([0]), TestSupport.randomData(chunk + overhead + 1)] {
                XCTAssertThrowsError(try TestSupport.decrypt(encrypted + junk, key: key, ad: ad), "taille \(size)") {
                    XCTAssertEqual($0 as? LockError, .authenticationFailed)
                }
            }
        }
    }

    func testReorderedChunksAreRejected() throws {
        let key = makeKey()
        let encrypted = try TestSupport.encrypt(TestSupport.randomData(3 * chunk + 10), key: key, ad: ad, chunkSize: chunk)
        let size = chunk + overhead
        let first = prefixLength
        var swapped = encrypted
        let a = encrypted.subdata(in: first..<(first + size))
        let b = encrypted.subdata(in: (first + size)..<(first + 2 * size))
        swapped.replaceSubrange(first..<(first + size), with: b)
        swapped.replaceSubrange((first + size)..<(first + 2 * size), with: a)
        XCTAssertThrowsError(try TestSupport.decrypt(swapped, key: key, ad: ad)) {
            XCTAssertEqual($0 as? LockError, .authenticationFailed)
        }
    }

    func testNotALockFileIsRejected() throws {
        XCTAssertThrowsError(try TestSupport.decrypt(TestSupport.randomData(200), key: makeKey(), ad: ad)) {
            XCTAssertEqual($0 as? LockError, .invalidFormat("signature absente"))
        }
    }

    func testFileDescriptorStreamsRoundTrip() throws {
        // Fichiers temporaires contenant uniquement des données fictives,
        // supprimés à la fin du test.
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("lockcore-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let plaintext = TestSupport.randomData(5 * chunk + 3)
        let plainURL = directory.appendingPathComponent("clair-fictif.bin")
        let cipherURL = directory.appendingPathComponent("chiffre.bin")
        let outURL = directory.appendingPathComponent("sortie.bin")
        try plaintext.write(to: plainURL)
        FileManager.default.createFile(atPath: cipherURL.path, contents: nil)
        FileManager.default.createFile(atPath: outURL.path, contents: nil)

        let key = makeKey()
        do {
            let input = try FileHandle(forReadingFrom: plainURL)
            let output = try FileHandle(forWritingTo: cipherURL)
            defer { try? input.close(); try? output.close() }
            try FileCipher.encrypt(
                from: FileDescriptorSource(descriptor: input.fileDescriptor),
                to: FileDescriptorSink(descriptor: output.fileDescriptor),
                key: key, associatedData: ad, chunkSize: chunk
            )
        }
        do {
            let input = try FileHandle(forReadingFrom: cipherURL)
            let output = try FileHandle(forWritingTo: outURL)
            defer { try? input.close(); try? output.close() }
            try FileCipher.decrypt(
                from: FileDescriptorSource(descriptor: input.fileDescriptor),
                to: FileDescriptorSink(descriptor: output.fileDescriptor),
                key: key, associatedData: ad
            )
        }
        XCTAssertEqual(try Data(contentsOf: outURL), plaintext)
    }
}
