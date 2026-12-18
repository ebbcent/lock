import XCTest
@testable import LockCore

final class VaultKeyringTests: XCTestCase {
    let params = TestSupport.fastParameters

    func testCreateThenUnlockWithPassword() throws {
        let creation = try VaultKeyring.create(password: TestSupport.password(), parameters: params)
        let unlocked = try VaultKeyring.unlock(header: creation.header, password: TestSupport.password())
        XCTAssertTrue(unlocked.key.constantTimeEquals(creation.masterKey.key))
        let fileID = MasterKey.newFileID()
        XCTAssertTrue(try unlocked.fileKey(fileID: fileID).constantTimeEquals(creation.masterKey.fileKey(fileID: fileID)))
    }

    func testWrongPasswordIsRejected() throws {
        let creation = try VaultKeyring.create(password: TestSupport.password(), parameters: params)
        XCTAssertThrowsError(try VaultKeyring.unlock(header: creation.header, password: TestSupport.password("mauvais-mot-de-passe"))) {
            XCTAssertEqual($0 as? LockError, .wrongPasswordOrTampered)
        }
        XCTAssertThrowsError(try VaultKeyring.unlock(header: creation.header, password: TestSupport.password("")))
    }

    func testUnicodeNormalizationOfPassword() throws {
        // « é » composé (U+00E9) et décomposé (e + U+0301) : même mot de passe.
        let creation = try VaultKeyring.create(password: TestSupport.password("caf\u{00E9}"), parameters: params)
        XCTAssertNoThrow(try VaultKeyring.unlock(header: creation.header, password: TestSupport.password("cafe\u{0301}")))
    }

    func testRecoveryKeyUnlocksAndSurvivesTextRoundTrip() throws {
        let creation = try VaultKeyring.create(password: TestSupport.password(), parameters: params)
        let text = creation.recoveryKey.displayString()
        let parsed = try RecoveryKey(parsing: text.lowercased().replacingOccurrences(of: "-", with: " "))
        let unlocked = try VaultKeyring.unlock(header: creation.header, recoveryKey: parsed)
        XCTAssertTrue(unlocked.key.constantTimeEquals(creation.masterKey.key))
    }

    func testWrongOrMistypedRecoveryKeyIsRejected() throws {
        let creation = try VaultKeyring.create(password: TestSupport.password(), parameters: params)
        let other = RecoveryKey.generate()
        XCTAssertThrowsError(try VaultKeyring.unlock(header: creation.header, recoveryKey: other)) {
            XCTAssertEqual($0 as? LockError, .wrongRecoveryKeyOrTampered)
        }
        // Une faute de frappe est détectée par le contrôle avant tout déchiffrement.
        var text = Array(creation.recoveryKey.displayString())
        text[0] = text[0] == "A" ? "B" : "A"
        XCTAssertThrowsError(try RecoveryKey(parsing: String(text))) {
            XCTAssertEqual($0 as? LockError, .invalidRecoveryKey)
        }
        XCTAssertThrowsError(try RecoveryKey(parsing: "pas une cle"))
        XCTAssertThrowsError(try RecoveryKey(parsing: ""))
    }

    func testTamperedHeaderFieldsAreRejected() throws {
        let creation = try VaultKeyring.create(password: TestSupport.password(), parameters: params)
        let header = creation.header
        var mutations: [(String, VaultHeader)] = []

        var h = header; h.kdf.parameters.opsLimit += 1; mutations.append(("opsLimit", h))
        h = header; h.kdf.parameters.memLimitBytes *= 2; mutations.append(("memLimit", h))
        h = header; h.kdf.salt = h.kdf.salt.flippingBit(at: 0); mutations.append(("sel", h))
        h = header; h.vaultID = h.vaultID.flippingBit(at: 3); mutations.append(("vaultID", h))
        h = header; h.passwordSlot = h.passwordSlot.flippingBit(at: 30); mutations.append(("passwordSlot", h))
        h = header; h.passwordSlot = h.recoverySlot; mutations.append(("slots intervertis", h))

        for (name, mutated) in mutations {
            XCTAssertThrowsError(try VaultKeyring.unlock(header: mutated, password: TestSupport.password()), name) {
                XCTAssertEqual($0 as? LockError, .wrongPasswordOrTampered, name)
            }
        }

        h = header; h.recoverySlot = h.recoverySlot.flippingBit(at: 30)
        XCTAssertThrowsError(try VaultKeyring.unlock(header: h, recoveryKey: creation.recoveryKey))
        h = header; h.vaultID = h.vaultID.flippingBit(at: 0)
        XCTAssertThrowsError(try VaultKeyring.unlock(header: h, recoveryKey: creation.recoveryKey))
    }

    func testOutOfBoundsOrUnknownHeaderIsRefusedBeforeDerivation() throws {
        let header = try VaultKeyring.create(password: TestSupport.password(), parameters: params).header

        var h = header; h.formatVersion = 2
        XCTAssertThrowsError(try VaultKeyring.unlock(header: h, password: TestSupport.password())) {
            XCTAssertEqual($0 as? LockError, .unsupportedVersion(2))
        }
        h = header; h.kdf.parameters.memLimitBytes = 64 << 30   // 64 Gio : refusé
        XCTAssertThrowsError(try VaultKeyring.unlock(header: h, password: TestSupport.password())) {
            guard case .unsupportedParameters = $0 as? LockError else { return XCTFail("\($0)") }
        }
        h = header; h.kdf.algorithm = "scrypt"
        XCTAssertThrowsError(try VaultKeyring.unlock(header: h, password: TestSupport.password()))
        h = header; h.kdf.salt = Data(count: 8)
        XCTAssertThrowsError(try VaultKeyring.unlock(header: h, password: TestSupport.password()))
    }

    func testHeaderJSONRoundTripAndNoSecretInside() throws {
        let password = "mot-de-passe-fictif-reconnaissable"
        let creation = try VaultKeyring.create(password: TestSupport.password(password), parameters: params)
        let json = try creation.header.encoded()
        let decoded = try VaultHeader.decode(json)
        XCTAssertEqual(decoded, creation.header)
        XCTAssertNoThrow(try VaultKeyring.unlock(header: decoded, password: TestSupport.password(password)))

        let text = String(decoding: json, as: UTF8.self)
        XCTAssertFalse(text.contains(password))
        XCTAssertNil(json.range(of: creation.masterKey.key.unprotectedData()))
        XCTAssertThrowsError(try VaultHeader.decode(Data("{".utf8)))
    }

    func testChangePasswordKeepsMasterKeyAndRecovery() throws {
        let creation = try VaultKeyring.create(password: TestSupport.password("ancien"), parameters: params)
        let updated = try VaultKeyring.changePassword(
            header: creation.header, masterKey: creation.masterKey,
            newPassword: TestSupport.password("nouveau"), parameters: params
        )
        XCTAssertNotEqual(updated.kdf.salt, creation.header.kdf.salt)
        XCTAssertThrowsError(try VaultKeyring.unlock(header: updated, password: TestSupport.password("ancien")))
        let unlocked = try VaultKeyring.unlock(header: updated, password: TestSupport.password("nouveau"))
        XCTAssertTrue(unlocked.key.constantTimeEquals(creation.masterKey.key))
        XCTAssertNoThrow(try VaultKeyring.unlock(header: updated, recoveryKey: creation.recoveryKey))
    }

    func testDerivedKeysAreDistinct() throws {
        let master = try VaultKeyring.create(password: TestSupport.password(), parameters: params).masterKey
        let idA = MasterKey.newFileID(), idB = MasterKey.newFileID()
        XCTAssertNotEqual(idA, idB)
        let keyA = try master.fileKey(fileID: idA)
        XCTAssertFalse(keyA.constantTimeEquals(try master.fileKey(fileID: idB)))
        XCTAssertFalse(keyA.constantTimeEquals(try master.indexKey()))
        XCTAssertFalse(keyA.constantTimeEquals(master.key))
        XCTAssertThrowsError(try master.fileKey(fileID: Data(count: 4)))
    }

    func testEndToEndFileThroughVault() throws {
        let creation = try VaultKeyring.create(password: TestSupport.password(), parameters: params)
        let fileID = MasterKey.newFileID()
        let plaintext = TestSupport.randomData(10_000)
        let encrypted = try TestSupport.encrypt(
            plaintext, key: creation.masterKey.fileKey(fileID: fileID),
            ad: creation.masterKey.fileAssociatedData(fileID: fileID)
        )
        let reopened = try VaultKeyring.unlock(header: creation.header, password: TestSupport.password())
        let decrypted = try TestSupport.decrypt(
            encrypted, key: reopened.fileKey(fileID: fileID),
            ad: reopened.fileAssociatedData(fileID: fileID)
        )
        XCTAssertEqual(decrypted, plaintext)
    }

    func testSecureBytesWipe() {
        let bytes = SecureBytes.random(count: 64)
        bytes.wipe()
        XCTAssertEqual(bytes.unprotectedData(), Data(count: 64))
    }
}
