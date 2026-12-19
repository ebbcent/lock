#if DEBUG
import AppKit
import LockCore
import PDFKit
import SwiftUI

/// Mode démonstration, compilé uniquement en version de développement (DEBUG)
/// et lancé seulement avec l'argument `-demo-screenshots`.
///
/// Il crée un coffre jetable rempli de données fictives, parcourt les écrans,
/// enregistre une capture de la fenêtre à chaque étape (dans le conteneur de
/// l'app), supprime le coffre puis quitte. Sert à valider l'interface depuis
/// GitHub Actions, sans Mac.
@MainActor
enum DemoScreenshots {
    private static weak var model: AppModel?

    static func run(_ model: AppModel) async {
        self.model = model
        log("démarrage")
        let output = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("demo-screenshots", isDirectory: true)
        try? FileManager.default.removeItem(at: output)
        try? FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let workDir = FileManager.default.temporaryDirectory.appendingPathComponent("demo-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
        let vaultURL = workDir.appendingPathComponent("Coffre de démonstration.vault")
        defer {
            try? FileManager.default.removeItem(at: workDir)
            log("terminé : \(output.path)")
            NSApp.terminate(nil)
        }

        model.forgetVault()
        await pause(2)
        await snap("01-accueil", to: output)

        model.screen = .create
        await pause()
        await snap("02-creation", to: output)

        let fast = Argon2idParameters(opsLimit: 1, memLimitBytes: 8 << 20)
        log("création du coffre")
        await model.createVault(at: vaultURL, password: "mot-de-passe-fictif-demo", parameters: fast)
        await pause()
        await snap("03-cle-de-recuperation", to: output)
        model.finishRecoveryKey()

        // Données fictives.
        let passport = await model.add(content: SecureBytes(copying: specimenImage()), kind: .document,
                                       name: "Passeport (spécimen)", tags: ["papiers"],
                                       originalFilename: "passeport-specimen.png")
        _ = await model.add(content: SecureBytes(copying: specimenPDF()), kind: .document,
                        name: "Relevé bancaire (fictif)", tags: ["banque"], originalFilename: "releve-fictif.pdf")
        _ = await model.add(content: SecureBytes(copying: Array("Contrat fictif\nClause 1 : exemple.".utf8)), kind: .document,
                        name: "Contrat (exemple)", tags: ["papiers"], originalFilename: "contrat-exemple.txt")

        var login = SecretRecord.Template.login.makeRecord()
        login.fields[0].value = "alex.exemple@example.com"
        login.fields[1].value = "mot-de-passe-fictif-123"
        login.fields[2].value = "example.com"
        let account = await model.addSecret(name: "Messagerie (fictive)", record: login, tags: ["perso"])
        var api = SecretRecord.Template.apiKey.makeRecord()
        api.fields[0].value = "sk-fictive-0000-1111-2222"
        api.fields[1].value = "Service météo (exemple)"
        _ = await model.addSecret(name: "Clé API météo (fictive)", record: api, tags: ["dev"])
        let note = await model.addNote(name: "Idées (fictives)",
                                       text: "Liste d'exemple\n\n• Renouveler le passeport (spécimen)\n• Ranger les relevés fictifs\n",
                                       tags: ["perso"])

        if let passport {
            model.sidebarSelection = .kind(.document)
            model.selectedItemID = passport.id
        }
        await pause(3)
        await snap("04-documents", to: output)

        if let account {
            model.sidebarSelection = .kind(.secret)
            model.selectedItemID = account.id
        }
        await pause(3)
        await snap("05-secrets", to: output)

        if let note {
            model.sidebarSelection = .kind(.note)
            model.selectedItemID = note.id
        }
        await pause(3)
        await snap("06-notes", to: output)

        model.sidebarSelection = .all
        model.selectedItemID = nil
        await pause(2)
        await snap("07-tout", to: output)

        let mainWindow = NSApp.windows.first { $0.isVisible && $0.contentView != nil }
        NSApp.activate(ignoringOtherApps: true)
        NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)
        await pause(2)
        for window in NSApp.windows {
            log("fenêtre : « \(window.title) », id \(window.identifier?.rawValue ?? "-"), visible \(window.isVisible)")
        }
        let settings = NSApp.windows.first { $0.isVisible && $0 !== mainWindow && $0.contentView != nil && $0.frame.width > 200 }
        log(settings == nil ? "fenêtre Réglages introuvable" : "fenêtre Réglages trouvée")
        await snap("08-reglages", to: output, window: settings)
        settings?.close()

        await runChecks(model, password: "mot-de-passe-fictif-demo", workDir: workDir, output: output)
        model.lock()
        model.forgetVault()
    }

    // MARK: - Vérifications automatiques (verdict lu par la CI)

    private static var passed = 0
    private static var failed = 0

    private static func check(_ condition: Bool, _ label: String) {
        if condition { passed += 1 } else { failed += 1 }
        log("TEST \(condition ? "OK" : "ÉCHEC") : \(label)")
    }

    private static func runChecks(_ model: AppModel, password: String, workDir: URL, output: URL) async {
        // 1. Inactivité : délai ramené à 2 s, puis aucune action pendant 8 s.
        model.autoLock.overrideDelay = 2
        await pause(AutoLock.checkInterval + 3)
        check(!model.isOpen && model.lastAutoLockReason == AutoLock.Reason.inactivity.rawValue,
              "verrouillage après inactivité")
        await snap("09-verrouille-auto", to: output)
        model.autoLock.overrideDelay = nil

        // 2. Mise en veille (notification envoyée dans l'app).
        await model.unlock(password: password)
        check(model.isOpen, "déverrouillage")
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.willSleepNotification, object: NSWorkspace.shared)
        await pause(1)
        check(!model.isOpen && model.lastAutoLockReason == AutoLock.Reason.sleep.rawValue, "verrouillage à la mise en veille")

        // 3. Verrouillage de session : notification système envoyée par un autre
        //    processus (le script de CI), comme le ferait macOS.
        await model.unlock(password: password)
        await requestAction("screenlock", in: output)
        await pause(2)
        check(!model.isOpen && model.lastAutoLockReason == AutoLock.Reason.screenLocked.rawValue,
              "verrouillage de la session (notification distribuée)")

        // 4. Sauvegarde puis restauration dans un nouveau coffre.
        await model.unlock(password: password)
        let count = model.items.count
        let backup = workDir.appendingPathComponent("demo.lockbackup")
        await model.exportBackup(to: backup)
        check(FileManager.default.fileExists(atPath: backup.path), "sauvegarde écrite")
        let restored = workDir.appendingPathComponent("Coffre restauré.vault")
        let ok = await model.restoreBackup(from: backup, to: restored, secret: password, useRecoveryKey: false)
        check(ok && model.screen == .unlock && model.vaultURL == restored, "restauration")
        await model.unlock(password: password)
        check(model.isOpen && model.items.count == count && count > 0, "contenu du coffre restauré (\(count) éléments)")

        // 5. Nouvelle clé de récupération.
        await model.regenerateRecoveryKey()
        check(model.screen == .recoveryKey && model.recoveryKeyIsReplacement, "nouvelle clé de récupération")
        await pause(1)
        await snap("10-nouvelle-cle", to: output)
        model.finishRecoveryKey()

        log("TESTS : \(passed) OK, \(failed) ÉCHEC")
    }

    /// Demande au script de CI d'exécuter une action, puis attend qu'il l'ait faite.
    private static func requestAction(_ action: String, in directory: URL) async {
        let file = directory.appendingPathComponent("\(action).action")
        try? action.write(to: file, atomically: true, encoding: .utf8)
        for _ in 0..<150 where FileManager.default.fileExists(atPath: file.path) {
            await pause(0.2)
        }
        try? FileManager.default.removeItem(at: file)
    }

    /// Journal non mis en tampon (la sortie standard l'est quand elle est redirigée).
    private static func log(_ message: String) {
        FileHandle.standardError.write(Data("[demo] \(message)\n".utf8))
    }

    private static func pause(_ seconds: Double = 1.5) async {
        try? await Task.sleep(for: .seconds(seconds))
    }

    /// Capture de la fenêtre entière (barre de titre et barre d'outils comprises).
    ///
    /// Deux captures : l'une faite par l'app elle-même (qui ne rend pas toujours
    /// les matériaux translucides), l'autre demandée au script de CI, qui lance
    /// `screencapture` sur la fenêtre : l'app dépose un fichier `.request`
    /// contenant le numéro de fenêtre et attend que le script l'efface.
    private static func snap(_ name: String, to directory: URL, window preferred: NSWindow? = nil) async {
        log("\(name) : \(NSApp.windows.count) fenêtre(s), écran \(model.map { "\($0.screen)" } ?? "?")")
        var found = preferred ?? NSApp.windows.first(where: { $0.isVisible && $0.contentView != nil && $0.frame.width >= 820 })
        for _ in 0..<20 where found == nil {
            await pause(0.5)
            found = NSApp.windows.first(where: { $0.isVisible && $0.contentView != nil && $0.frame.width >= 820 })
        }
        guard let window = found, let content = window.contentView else {
            log("\(name) : aucune fenêtre visible")
            return
        }
        let request = directory.appendingPathComponent("\(name).request")
        try? String(window.windowNumber).write(to: request, atomically: true, encoding: .utf8)
        for _ in 0..<40 where FileManager.default.fileExists(atPath: request.path) {
            await pause(0.2)
        }
        try? FileManager.default.removeItem(at: request)
        let view = content.superview ?? content
        let bounds = view.bounds
        guard let representation = view.bitmapImageRepForCachingDisplay(in: bounds) else { return }
        view.cacheDisplay(in: bounds, to: representation)
        if let png = representation.representation(using: .png, properties: [:]) {
            try? png.write(to: directory.appendingPathComponent("\(name).png"))
        }
    }

    /// Image fictive dessinée à la volée, marquée SPÉCIMEN.
    private static func specimenImage() -> Data {
        let size = NSSize(width: 900, height: 600)
        let image = NSImage(size: size, flipped: false) { rect in
            NSColor(calibratedRed: 0.86, green: 0.90, blue: 0.96, alpha: 1).setFill()
            NSBezierPath(roundedRect: rect, xRadius: 24, yRadius: 24).fill()
            NSColor(calibratedWhite: 0.75, alpha: 1).setFill()
            NSBezierPath(roundedRect: NSRect(x: 60, y: 160, width: 240, height: 300), xRadius: 12, yRadius: 12).fill()
            let title: [NSAttributedString.Key: Any] = [.font: NSFont.boldSystemFont(ofSize: 40), .foregroundColor: NSColor.darkGray]
            ("PASSEPORT" as NSString).draw(at: NSPoint(x: 340, y: 420), withAttributes: title)
            let body: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 26), .foregroundColor: NSColor.gray]
            ("Nom : EXEMPLE\nPrénom : Alex\nN° : 00XX00000" as NSString).draw(at: NSPoint(x: 340, y: 230), withAttributes: body)
            let stamp: [NSAttributedString.Key: Any] = [.font: NSFont.boldSystemFont(ofSize: 90), .foregroundColor: NSColor.systemRed.withAlphaComponent(0.35)]
            ("SPÉCIMEN" as NSString).draw(at: NSPoint(x: 210, y: 40), withAttributes: stamp)
            return true
        }
        guard let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
              let png = rep.representation(using: .png, properties: [:]) else { return Data() }
        return png
    }

    /// PDF fictif d'une page.
    private static func specimenPDF() -> Data {
        let document = PDFDocument()
        let image = NSImage(size: NSSize(width: 595, height: 842), flipped: false) { rect in
            NSColor.white.setFill(); rect.fill()
            let title: [NSAttributedString.Key: Any] = [.font: NSFont.boldSystemFont(ofSize: 24)]
            ("Relevé de compte (fictif)" as NSString).draw(at: NSPoint(x: 50, y: 760), withAttributes: title)
            let body: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 14)]
            ("Banque Exemple\nCompte n° 0000 0000 0000\n\n01/12  Opération fictive     -12,00 €\n05/12  Virement d'exemple   +100,00 €" as NSString)
                .draw(at: NSPoint(x: 50, y: 600), withAttributes: body)
            return true
        }
        if let page = PDFPage(image: image) { document.insert(page, at: 0) }
        return document.dataRepresentation() ?? Data()
    }
}
#endif
