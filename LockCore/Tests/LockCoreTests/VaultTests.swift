import XCTest
@testable import LockCore

final class VaultTests: XCTestCase {
    var directory: URL!
    var vaultURL: URL { directory.appendingPathComponent("Test.vault", isDirectory: true) }
    let params = TestSupport.fastParameters

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("lockcore-vault-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    func makeVault() throws -> (Vault, RecoveryKey) {
        let result = try Vault.create(at: vaultURL, password: TestSupport.password(), parameters: params)
        return (result.vault, result.recoveryKey)
    }

    func content(of item: VaultItem, in vault: Vault) throws -> Data {
        let sink = DataSink()
        try vault.extract(item, to: sink)
        return sink.data
    }

    // MARK: - Cycle de vie

    func testCreateLayout() throws {
        let (vault, _) = try makeVault()
        defer { vault.lock() }
        let names = Set(try FileManager.default.contentsOfDirectory(atPath: vaultURL.path))
        XCTAssertTrue(names.isSuperset(of: ["header.json", "index.enc", "objects", ".metadata_never_index", ".lock"]))
        let attributes = try FileManager.default.attributesOfItem(atPath: vaultURL.path)
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o700)
        XCTAssertTrue(vault.items.isEmpty)
    }

    func testCreateRefusesExistingPath() throws {
        try FileManager.default.createDirectory(at: vaultURL, withIntermediateDirectories: true)
        XCTAssertThrowsError(try Vault.create(at: vaultURL, password: TestSupport.password(), parameters: params)) {
            XCTAssertEqual($0 as? VaultError, .vaultAlreadyExists(self.vaultURL.path))
        }
    }

    func testAddListReopenExtract() throws {
        let document = TestSupport.randomData(200_000)
        let secret = Data("CLE_API_FICTIVE=0000-test-0000".utf8)
        let note = Data("Note fictive\navec plusieurs lignes, é à ç".utf8)
        do {
            let (vault, _) = try makeVault()
            defer { vault.lock() }
            try vault.add(from: DataSource(document), kind: .document, name: "Scan fictif", tags: ["papiers", " papiers ", ""], originalFilename: "scan.pdf")
            try vault.add(from: DataSource(secret), kind: .secret, name: "Clé API fictive")
            try vault.add(from: DataSource(note), kind: .note, name: "Note fictive", tags: ["perso"])
            try vault.add(from: DataSource(Data()), kind: .note, name: "Note vide")
        }
        let vault = try Vault.open(at: vaultURL, password: TestSupport.password())
        defer { vault.lock() }
        XCTAssertEqual(vault.items.count, 4)
        let scan = try vault.find("Scan fictif")
        XCTAssertEqual(scan.kind, .document)
        XCTAssertEqual(scan.tags, ["papiers"])
        XCTAssertEqual(scan.size, Int64(document.count))
        XCTAssertEqual(scan.originalFilename, "scan.pdf")
        XCTAssertEqual(try content(of: scan, in: vault), document)
        XCTAssertEqual(try content(of: vault.find("Clé API fictive"), in: vault), secret)
        XCTAssertEqual(try content(of: vault.find("Note fictive"), in: vault), note)
        XCTAssertEqual(try content(of: vault.find("Note vide"), in: vault), Data())
        XCTAssertTrue(try vault.check().isHealthy)
    }

    func testNothingReadableOnDisk() throws {
        let name = "Passeport-fictif-reconnaissable"
        let body = Data("contenu-fictif-reconnaissable-123456".utf8)
        let (vault, _) = try makeVault()
        try vault.add(from: DataSource(body), kind: .document, name: name, tags: ["etiquette-reconnaissable"])
        vault.lock()

        let enumerator = FileManager.default.enumerator(at: vaultURL, includingPropertiesForKeys: nil)!
        for case let file as URL in enumerator {
            if (try? file.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true { continue }
            let data = try Data(contentsOf: file)
            for needle in [Data(name.utf8), body, Data("etiquette-reconnaissable".utf8)] {
                XCTAssertNil(data.range(of: needle), "texte en clair trouvé dans \(file.lastPathComponent)")
            }
        }
    }

    func testWrongPasswordAndRecoveryKey() throws {
        let (vault, recoveryKey) = try makeVault()
        try vault.add(from: DataSource(Data("x".utf8)), kind: .note, name: "n")
        vault.lock()
        XCTAssertThrowsError(try Vault.open(at: vaultURL, password: TestSupport.password("mauvais"))) {
            XCTAssertEqual($0 as? LockError, .wrongPasswordOrTampered)
        }
        let recovered = try Vault.open(at: vaultURL, recoveryKey: recoveryKey)
        XCTAssertEqual(recovered.items.count, 1)
        try recovered.changePassword(to: TestSupport.password("nouveau-mot-de-passe"), parameters: params)
        recovered.lock()
        XCTAssertThrowsError(try Vault.open(at: vaultURL, password: TestSupport.password()))
        let reopened = try Vault.open(at: vaultURL, password: TestSupport.password("nouveau-mot-de-passe"))
        XCTAssertEqual(reopened.items.count, 1)
        reopened.lock()
    }

    func testOpenRefusesNonVault() throws {
        XCTAssertThrowsError(try Vault.open(at: directory, password: TestSupport.password())) {
            XCTAssertEqual($0 as? VaultError, .notAVault(self.directory.path))
        }
    }

    // MARK: - Verrou et verrouillage

    func testVaultCannotBeOpenedTwice() throws {
        let (vault, _) = try makeVault()
        XCTAssertThrowsError(try Vault.open(at: vaultURL, password: TestSupport.password())) {
            XCTAssertEqual($0 as? VaultError, .vaultBusy)
        }
        vault.lock()
        XCTAssertNoThrow(try Vault.open(at: vaultURL, password: TestSupport.password()).lock())
    }

    func testLockedVaultRefusesEverything() throws {
        let (vault, _) = try makeVault()
        let item = try vault.add(from: DataSource(Data("x".utf8)), kind: .note, name: "n")
        vault.lock()
        XCTAssertTrue(vault.isLocked)
        XCTAssertTrue(vault.items.isEmpty)
        XCTAssertThrowsError(try vault.extract(item, to: DataSink())) {
            XCTAssertEqual($0 as? VaultError, .vaultLocked)
        }
        XCTAssertThrowsError(try vault.add(from: DataSource(Data()), kind: .note, name: "m"))
    }

    // MARK: - Modifications

    func testRemoveAndUpdate() throws {
        let (vault, _) = try makeVault()
        defer { vault.lock() }
        let item = try vault.add(from: DataSource(Data("a".utf8)), kind: .note, name: "Avant")
        let renamed = try vault.updateMetadata(of: item, name: "Après", tags: ["t"])
        XCTAssertEqual(renamed.name, "Après")
        XCTAssertEqual(try vault.find("Après").tags, ["t"])
        XCTAssertThrowsError(try vault.updateMetadata(of: item, name: "   "))

        try vault.remove(renamed)
        XCTAssertTrue(vault.items.isEmpty)
        let objects = try FileManager.default.contentsOfDirectory(atPath: vaultURL.appendingPathComponent("objects").path)
        XCTAssertTrue(objects.isEmpty)
        XCTAssertThrowsError(try vault.find("Après"))
    }

    func testFindByNameOrIDPrefix() throws {
        let (vault, _) = try makeVault()
        defer { vault.lock() }
        let a = try vault.add(from: DataSource(Data()), kind: .note, name: "Doublon")
        try vault.add(from: DataSource(Data()), kind: .note, name: "Doublon")
        XCTAssertThrowsError(try vault.find("Doublon")) {
            XCTAssertEqual($0 as? VaultError, .ambiguousItem("Doublon"))
        }
        XCTAssertEqual(try vault.find(String(a.id.prefix(12))).id, a.id)
        XCTAssertEqual(try vault.find(String(a.id.prefix(12)).uppercased()).id, a.id)
        XCTAssertThrowsError(try vault.find("abc"))   // trop court pour un identifiant
        XCTAssertThrowsError(try vault.add(from: DataSource(Data()), kind: .note, name: " \n"))
    }

    // MARK: - Extraction vers un fichier

    func testExtractToNewFile() throws {
        let (vault, _) = try makeVault()
        defer { vault.lock() }
        let body = TestSupport.randomData(5000)
        let item = try vault.add(from: DataSource(body), kind: .document, name: "doc")
        let output = directory.appendingPathComponent("sortie-fictive.bin")
        try vault.extract(item, toNewFileAt: output)
        XCTAssertEqual(try Data(contentsOf: output), body)
        let attributes = try FileManager.default.attributesOfItem(atPath: output.path)
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o600)
        XCTAssertThrowsError(try vault.extract(item, toNewFileAt: output)) {
            XCTAssertEqual($0 as? VaultError, .outputExists(output.path))
        }
    }

    func testCorruptedObjectIsRefusedAndPartialOutputRemoved() throws {
        let (vault, _) = try makeVault()
        defer { vault.lock() }
        let item = try vault.add(from: DataSource(TestSupport.randomData(300_000)), kind: .document, name: "doc")
        let objectURL = vaultURL.appendingPathComponent("objects/\(item.id).enc")
        var data = try Data(contentsOf: objectURL)
        data[data.count - 5] ^= 0x01      // altération dans le dernier bloc
        try data.write(to: objectURL)

        let output = directory.appendingPathComponent("sortie-partielle.bin")
        XCTAssertThrowsError(try vault.extract(item, toNewFileAt: output)) {
            XCTAssertEqual($0 as? LockError, .authenticationFailed)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: output.path), "sortie partielle laissée sur le disque")
        let report = try vault.check()
        XCTAssertEqual(report.corrupted.map(\.id), [item.id])
        XCTAssertFalse(report.isHealthy)
    }

    // MARK: - Vérification et pannes

    func testCheckFindsMissingOrphanAndTemporaryFiles() throws {
        let (vault, _) = try makeVault()
        defer { vault.lock() }
        let gone = try vault.add(from: DataSource(Data("a".utf8)), kind: .note, name: "disparu")
        try FileManager.default.removeItem(at: vaultURL.appendingPathComponent("objects/\(gone.id).enc"))
        let objects = vaultURL.appendingPathComponent("objects")
        try Data("orphelin".utf8).write(to: objects.appendingPathComponent(String(repeating: "a", count: 64) + ".enc"))
        try Data("tmp".utf8).write(to: objects.appendingPathComponent(".tmp-0011223344556677"))

        let report = try vault.check()
        XCTAssertEqual(report.missing.map(\.id), [gone.id])
        XCTAssertEqual(report.orphans.count, 1)
        XCTAssertEqual(report.temporaryFiles.count, 1)
        XCTAssertThrowsError(try vault.extract(gone, to: DataSink())) {
            XCTAssertEqual($0 as? VaultError, .itemMissing("disparu"))
        }
    }

    func testTamperedOrSwappedIndexIsRefused() throws {
        let (vault, _) = try makeVault()
        try vault.add(from: DataSource(Data("a".utf8)), kind: .note, name: "n")
        vault.lock()
        let indexURL = vaultURL.appendingPathComponent("index.enc")
        let original = try Data(contentsOf: indexURL)

        try original.flippingBit(at: original.count / 2).write(to: indexURL)
        XCTAssertThrowsError(try Vault.open(at: vaultURL, password: TestSupport.password())) {
            XCTAssertEqual($0 as? VaultError, .indexTampered)
        }

        // L'index d'un autre coffre (même mot de passe) est refusé lui aussi.
        let otherURL = directory.appendingPathComponent("Autre.vault")
        let other = try Vault.create(at: otherURL, password: TestSupport.password(), parameters: params)
        other.vault.lock()
        try Data(contentsOf: otherURL.appendingPathComponent("index.enc")).write(to: indexURL)
        XCTAssertThrowsError(try Vault.open(at: vaultURL, password: TestSupport.password())) {
            XCTAssertEqual($0 as? VaultError, .indexTampered)
        }

        try original.write(to: indexURL)
        XCTAssertNoThrow(try Vault.open(at: vaultURL, password: TestSupport.password()).lock())
    }

    func testObjectMovedToAnotherItemIsRefused() throws {
        // Remplacer le fichier chiffré d'un élément par celui d'un autre doit échouer.
        let (vault, _) = try makeVault()
        defer { vault.lock() }
        let a = try vault.add(from: DataSource(Data("contenu A".utf8)), kind: .note, name: "A")
        let b = try vault.add(from: DataSource(Data("contenu B".utf8)), kind: .note, name: "B")
        let objects = vaultURL.appendingPathComponent("objects")
        let dataB = try Data(contentsOf: objects.appendingPathComponent("\(b.id).enc"))
        try dataB.write(to: objects.appendingPathComponent("\(a.id).enc"))
        XCTAssertThrowsError(try vault.extract(a, to: DataSink())) {
            XCTAssertEqual($0 as? LockError, .authenticationFailed)
        }
    }

    func testFailedAddLeavesNoTrace() throws {
        let (vault, _) = try makeVault()
        defer { vault.lock() }
        XCTAssertThrowsError(try vault.add(from: FailingSource(), kind: .document, name: "échec"))
        XCTAssertTrue(vault.items.isEmpty)
        let objects = try FileManager.default.contentsOfDirectory(atPath: vaultURL.appendingPathComponent("objects").path)
        XCTAssertTrue(objects.isEmpty, "fichier laissé après un échec : \(objects)")
        XCTAssertTrue(try vault.check().isHealthy)
    }

    func testPasswordNormalizationFromRawBytes() throws {
        // Mot de passe saisi en octets bruts décomposés (comme au terminal) et
        // mot de passe NFC venant de l'interface : même coffre.
        let decomposed = SecureBytes(copying: Data("cafe\u{0301}-fictif".utf8))
        let created = try Vault.create(at: vaultURL, password: decomposed, parameters: params)
        created.vault.lock()
        XCTAssertNoThrow(try Vault.open(at: vaultURL, password: TestSupport.password("caf\u{00E9}-fictif")).lock())
    }
}

/// Source qui échoue au milieu de la lecture (fichier illisible, disque débranché…).
private final class FailingSource: ByteSource {
    private var calls = 0
    func read(into buffer: UnsafeMutableRawBufferPointer) throws -> Int {
        calls += 1
        if calls > 1 { throw LockError.io(EIO) }
        return buffer.count
    }
}
