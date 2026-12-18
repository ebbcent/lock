import XCTest
@testable import LockCore

/// Fonctions du noyau utilisées par l'application (étape 3).
final class AppSupportTests: XCTestCase {
    var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("lockcore-app-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    func makeVault() throws -> Vault {
        try Vault.create(at: directory.appendingPathComponent("App.vault"), password: TestSupport.password(),
                         parameters: TestSupport.fastParameters).vault
    }

    func testSecretRecordRoundTripThroughVault() throws {
        let vault = try makeVault()
        defer { vault.lock() }
        var record = SecretRecord.Template.login.makeRecord()
        record.fields[0].value = "utilisateur-fictif"
        record.fields[1].value = "mot-de-passe-fictif-é"
        let item = try vault.add(from: SecureBytesSource(try record.encoded()), kind: .secret, name: "Compte fictif")
        let decoded = SecretRecord.decode(try vault.readContent(of: item))
        XCTAssertEqual(decoded, record)
        XCTAssertTrue(decoded.fields[1].isConcealed)
        XCTAssertFalse(decoded.fields[0].isConcealed)
    }

    func testPlainTextSecretBecomesSingleField() throws {
        let decoded = SecretRecord.decode(SecureBytes(copying: Data("CLE_FICTIVE=123\n".utf8)))
        XCTAssertEqual(decoded.fields.count, 1)
        XCTAssertEqual(decoded.fields[0].label, "Secret")
        XCTAssertEqual(decoded.fields[0].value, "CLE_FICTIVE=123")
    }

    func testEveryTemplateHasFields() {
        for template in SecretRecord.Template.allCases {
            XCTAssertFalse(template.makeRecord().fields.isEmpty, template.label)
        }
    }

    func testReplaceContentKeepsIdentityAndUpdatesSize() throws {
        let vault = try makeVault()
        defer { vault.lock() }
        let item = try vault.add(from: DataSource(Data("première version".utf8)), kind: .note, name: "Note")
        let newText = Data("seconde version, plus longue que la première".utf8)
        let updated = try vault.replaceContent(of: item, from: DataSource(newText))
        XCTAssertEqual(updated.id, item.id)
        XCTAssertEqual(updated.size, Int64(newText.count))
        XCTAssertEqual(try vault.readContent(of: updated).unprotectedData(), newText)
        XCTAssertTrue(try vault.check().isHealthy)
        let objects = try FileManager.default.contentsOfDirectory(
            atPath: directory.appendingPathComponent("App.vault/objects").path)
        XCTAssertEqual(objects.count, 1, "fichier temporaire ou ancien contenu laissé : \(objects)")
    }

    func testReplaceContentUsesFreshCiphertext() throws {
        let vault = try makeVault()
        defer { vault.lock() }
        let text = Data("même contenu".utf8)
        let item = try vault.add(from: DataSource(text), kind: .note, name: "Note")
        let objectURL = directory.appendingPathComponent("App.vault/objects/\(item.id).enc")
        let before = try Data(contentsOf: objectURL)
        try vault.replaceContent(of: item, from: DataSource(text))
        XCTAssertNotEqual(try Data(contentsOf: objectURL), before, "même chiffré réutilisé")
    }

    func testReadContentLimit() throws {
        let vault = try makeVault()
        defer { vault.lock() }
        let item = try vault.add(from: DataSource(TestSupport.randomData(5000)), kind: .document, name: "Doc")
        XCTAssertThrowsError(try vault.readContent(of: item, maxSize: 4000)) {
            XCTAssertEqual($0 as? VaultError, .itemTooLarge)
        }
        XCTAssertEqual(try vault.readContent(of: item).count, 5000)
        let empty = try vault.add(from: DataSource(Data()), kind: .note, name: "Vide")
        XCTAssertEqual(try vault.readContent(of: empty).count, 0)
    }

    func testPasswordStrength() {
        XCTAssertEqual(PasswordStrength.evaluate("court"), .tooShort)
        XCTAssertEqual(PasswordStrength.evaluate("abcdefgh"), .weak)
        XCTAssertEqual(PasswordStrength.evaluate("Abcdefgh1234"), .fair)
        XCTAssertEqual(PasswordStrength.evaluate("cheval batterie agrafe correct"), .strong)
        XCTAssertEqual(PasswordStrength.evaluate("UnTrèsLongMotDePasse2026"), .strong)
        XCTAssertTrue(PasswordStrength.weak < .strong)
    }
}
