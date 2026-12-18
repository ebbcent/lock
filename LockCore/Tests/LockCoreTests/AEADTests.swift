import XCTest
@testable import LockCore

final class AEADTests: XCTestCase {
    let ad = Data("donnees-associees-fictives".utf8)

    func testRoundTrip() throws {
        for size in [0, 1, 32, 1000] {
            let key = SecureBytes.random(count: AEAD.keyLength)
            let plaintext = TestSupport.randomData(size)
            let box = try AEAD.seal(SecureBytes(copying: plaintext), key: key, associatedData: ad)
            XCTAssertEqual(box.count, AEAD.nonceLength + size + AEAD.tagLength)
            XCTAssertEqual(try AEAD.open(box, key: key, associatedData: ad).unprotectedData(), plaintext)
        }
    }

    func testEveryAlteredBitIsRejected() throws {
        let key = SecureBytes.random(count: AEAD.keyLength)
        let box = try AEAD.seal(SecureBytes(copying: TestSupport.randomData(40)), key: key, associatedData: ad)
        for index in 0..<box.count {
            XCTAssertThrowsError(try AEAD.open(box.flippingBit(at: index), key: key, associatedData: ad)) {
                XCTAssertEqual($0 as? LockError, .authenticationFailed, "octet \(index)")
            }
        }
    }

    func testWrongKeyOrAssociatedDataIsRejected() throws {
        let key = SecureBytes.random(count: AEAD.keyLength)
        let box = try AEAD.seal(SecureBytes(copying: TestSupport.randomData(16)), key: key, associatedData: ad)
        XCTAssertThrowsError(try AEAD.open(box, key: .random(count: AEAD.keyLength), associatedData: ad))
        XCTAssertThrowsError(try AEAD.open(box, key: key, associatedData: ad + Data([0])))
        XCTAssertThrowsError(try AEAD.open(box.dropLast(), key: key, associatedData: ad))
        XCTAssertThrowsError(try AEAD.open(Data(), key: key, associatedData: ad))
    }

    func testNoncesAreUniqueAndCiphertextsDiffer() throws {
        let key = SecureBytes.random(count: AEAD.keyLength)
        let plaintext = SecureBytes(copying: Data(repeating: 0x41, count: 32))
        var nonces = Set<Data>()
        var boxes = Set<Data>()
        let count = 2000
        for _ in 0..<count {
            let box = try AEAD.seal(plaintext, key: key, associatedData: ad)
            nonces.insert(Data(box.prefix(AEAD.nonceLength)))
            boxes.insert(box)
        }
        XCTAssertEqual(nonces.count, count, "un nonce a été réutilisé")
        XCTAssertEqual(boxes.count, count, "deux chiffrements identiques du même texte")
    }
}
