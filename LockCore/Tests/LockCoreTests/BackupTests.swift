import XCTest
@testable import LockCore

/// Sauvegarde et restauration du coffre entier, nouvelle clé de récupération,
/// calibrage d'Argon2id. Toutes les données sont fictives.
final class BackupTests: XCTestCase {
    var directory: URL!
    var vaultURL: URL { directory.appendingPathComponent("Source.vault", isDirectory: true) }
    var backupURL: URL { directory.appendingPathComponent("sauvegarde.lockbackup") }
    var restoredURL: URL { directory.appendingPathComponent("Restaure.vault", isDirectory: true) }

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("lockcore-backup-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    /// Coffre avec quatre éléments, dont un vide et un de plusieurs blocs.
    @discardableResult
    func makeBackup() throws -> (contents: [String: Data], recoveryKey: RecoveryKey) {
        let (vault, recoveryKey) = try Vault.create(at: vaultURL, password: TestSupport.password(),
                                                   parameters: TestSupport.fastParameters)
        defer { vault.lock() }
        var contents: [String: Data] = [:]
        for (name, data) in [("Scan fictif", TestSupport.randomData(300_000)),
                             ("Clé fictive", Data("CLE=fictive".utf8)),
                             ("Note vide", Data()),
                             ("Note fictive", Data("Texte fictif é".utf8))] {
            contents[name] = data
            try vault.add(from: DataSource(data), kind: .note, name: name)
        }
        try VaultBackup.write(vault, toNewFileAt: backupURL)
        return (contents, recoveryKey)
    }

    func contents(of url: URL) throws -> [String: Data] {
        let vault = try Vault.open(at: url, password: TestSupport.password())
        defer { vault.lock() }
        var result: [String: Data] = [:]
        for item in vault.items {
            let sink = DataSink()
            try vault.extract(item, to: sink)
            result[item.name] = sink.data
        }
        return result
    }

    func assertRestoreFails(_ data: Data, file: StaticString = #filePath, line: UInt = #line) throws {
        try data.write(to: backupURL)
        XCTAssertThrowsError(try VaultBackup.restore(from: backupURL, to: restoredURL, password: TestSupport.password()),
                             file: file, line: line)
        XCTAssertFalse(FileManager.default.fileExists(atPath: restoredURL.path),
                       "aucun dossier partiel ne doit rester", file: file, line: line)
    }

    // MARK: - Aller-retour

    func testRoundTripWithPassword() throws {
        let (expected, _) = try makeBackup()
        try VaultBackup.restore(from: backupURL, to: restoredURL, password: TestSupport.password())
        XCTAssertEqual(try contents(of: restoredURL), expected)
        let names = try FileManager.default.contentsOfDirectory(atPath: restoredURL.path)
        XCTAssertFalse(names.contains(VaultBackup.restoreMarkerName))
        let attributes = try FileManager.default.attributesOfItem(atPath: backupURL.path)
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o600)
    }

    func testRoundTripWithRecoveryKey() throws {
        let (expected, recoveryKey) = try makeBackup()
        try VaultBackup.restore(from: backupURL, to: restoredURL, recoveryKey: recoveryKey)
        XCTAssertEqual(try contents(of: restoredURL), expected)
    }

    func testBackupDoesNotContainPlaintext() throws {
        let (vault, _) = try Vault.create(at: vaultURL, password: TestSupport.password(), parameters: TestSupport.fastParameters)
        let marker = Data("MARQUEUR-EN-CLAIR-FICTIF-0123456789".utf8)
        try vault.add(from: DataSource(marker), kind: .secret, name: "Nom-en-clair-fictif")
        try VaultBackup.write(vault, toNewFileAt: backupURL)
        vault.lock()
        let backup = try Data(contentsOf: backupURL)
        XCTAssertNil(backup.range(of: marker))
        XCTAssertNil(backup.range(of: Data("Nom-en-clair-fictif".utf8)))
    }

    // MARK: - Refus

    func testWrongPasswordRefused() throws {
        try makeBackup()
        XCTAssertThrowsError(try VaultBackup.restore(from: backupURL, to: restoredURL,
                                                     password: TestSupport.password("mauvais-mot-de-passe"))) {
            XCTAssertEqual($0 as? LockError, .wrongPasswordOrTampered)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: restoredURL.path))
    }

    func testExistingDestinationRefused() throws {
        try makeBackup()
        try FileManager.default.createDirectory(at: restoredURL, withIntermediateDirectories: true)
        XCTAssertThrowsError(try VaultBackup.restore(from: backupURL, to: restoredURL, password: TestSupport.password()))
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: restoredURL.path).isEmpty,
                      "le dossier existant ne doit pas être touché")
    }

    func testExistingBackupFileNotOverwritten() throws {
        try makeBackup()
        let vault = try Vault.open(at: vaultURL, password: TestSupport.password())
        defer { vault.lock() }
        XCTAssertThrowsError(try VaultBackup.write(vault, toNewFileAt: backupURL)) {
            XCTAssertEqual($0 as? VaultError, .outputExists(self.backupURL.path))
        }
    }

    func testTamperedBytesRefused() throws {
        try makeBackup()
        let original = try Data(contentsOf: backupURL)
        // Dans la signature, dans l'en-tête, au début, au milieu et à la fin du flux.
        let headerEnd = 12 + Int(original.readUInt32(at: 8))
        for position in [0, 20, headerEnd + 2, headerEnd + 40, original.count / 2, original.count - 1] {
            try assertRestoreFails(original.flippingBit(at: position))
        }
    }

    func testTruncatedAndExtendedRefused() throws {
        try makeBackup()
        let original = try Data(contentsOf: backupURL)
        for length in [0, 5, 12, 100, original.count / 2, original.count - 1] {
            try assertRestoreFails(original.prefix(length))
        }
        try assertRestoreFails(original + Data([0]))
    }

    func testForbiddenEntryNameRefused() throws {
        // Archive forgée avec la bonne clé, mais un nom qui sort du dossier.
        let (vault, _) = try Vault.create(at: vaultURL, password: TestSupport.password(), parameters: TestSupport.fastParameters)
        vault.lock()
        let headerData = try Data(contentsOf: vaultURL.appendingPathComponent("header.json"))
        let header = try VaultHeader.decode(headerData)
        let masterKey = try VaultKeyring.unlock(header: header, password: TestSupport.password())
        for badName in ["../evasion.enc", "objects/../../evasion.enc", "header.json", "objects/abc.enc"] {
            var archive = Data([VaultBackup.EntryType.file.rawValue])
            archive.appendUInt32(UInt32(badName.utf8.count))
            archive.append(Data(badName.utf8))
            archive.appendUInt64(4)
            archive.append(Data("XXXX".utf8))
            archive.append(VaultBackup.EntryType.end.rawValue)
            var file = VaultBackup.magic
            file.appendUInt32(UInt32(headerData.count))
            file.append(headerData)
            file.append(try TestSupport.encrypt(archive, key: try masterKey.backupKey(),
                                                ad: VaultBackup.associatedData(headerData: headerData)))
            try assertRestoreFails(file)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.deletingLastPathComponent()
            .appendingPathComponent("evasion.enc").path))
    }

    func testEntryNameValidation() {
        XCTAssertTrue(VaultBackup.isValidEntryName("index.enc"))
        XCTAssertTrue(VaultBackup.isValidEntryName("objects/" + String(repeating: "a1", count: 32) + ".enc"))
        XCTAssertFalse(VaultBackup.isValidEntryName("objects/" + String(repeating: "A1", count: 32) + ".enc"))
        XCTAssertFalse(VaultBackup.isValidEntryName("objects/../" + String(repeating: "a", count: 61) + ".enc"))
        XCTAssertFalse(VaultBackup.isValidEntryName("/index.enc"))
    }

    // MARK: - Nouvelle clé de récupération

    func testRegenerateRecoveryKey() throws {
        let (vault, oldKey) = try Vault.create(at: vaultURL, password: TestSupport.password(), parameters: TestSupport.fastParameters)
        try vault.add(from: DataSource(Data("contenu fictif".utf8)), kind: .note, name: "Note")
        let newKey = try vault.regenerateRecoveryKey()
        vault.lock()
        XCTAssertNotEqual(oldKey.displayString(), newKey.displayString())
        XCTAssertThrowsError(try Vault.open(at: vaultURL, recoveryKey: oldKey)) {
            XCTAssertEqual($0 as? LockError, .wrongRecoveryKeyOrTampered)
        }
        let byRecovery = try Vault.open(at: vaultURL, recoveryKey: newKey)
        XCTAssertEqual(byRecovery.items.count, 1)
        byRecovery.lock()
        let byPassword = try Vault.open(at: vaultURL, password: TestSupport.password())
        XCTAssertEqual(byPassword.items.count, 1)
        byPassword.lock()
    }

    // MARK: - Calibrage

    func testCalibrationChoice() {
        XCTAssertEqual(Argon2idParameters.choose(onePassAt1GiB: 0.3), Argon2idParameters(opsLimit: 4, memLimitBytes: 1 << 30))
        XCTAssertEqual(Argon2idParameters.choose(onePassAt1GiB: 0.6), Argon2idParameters(opsLimit: 3, memLimitBytes: 1 << 30))
        XCTAssertEqual(Argon2idParameters.choose(onePassAt1GiB: 1.2), Argon2idParameters(opsLimit: 3, memLimitBytes: 512 << 20))
        XCTAssertEqual(Argon2idParameters.choose(onePassAt1GiB: 2.5), Argon2idParameters(opsLimit: 3, memLimitBytes: 256 << 20))
        XCTAssertEqual(Argon2idParameters.choose(onePassAt1GiB: 30), Argon2idParameters(opsLimit: 3, memLimitBytes: 256 << 20))
        XCTAssertEqual(Argon2idParameters(opsLimit: 4, memLimitBytes: 1 << 30).summary, "1 Gio, 4 passes")
        XCTAssertEqual(Argon2idParameters(opsLimit: 3, memLimitBytes: 512 << 20).summary, "512 Mio, 3 passes")
    }
}
