import Foundation
import LockCore
#if canImport(Darwin)
import Darwin
#endif

/// Les commandes de l'outil. Chaque commande ouvre le coffre, agit, puis le
/// verrouille (clé effacée) avant de rendre la main : il n'y a aucune session
/// persistante entre deux commandes.
struct Commands {
    let passwordFromStdin: Bool
    static let minimumPasswordLength = 8

    // MARK: - Mots de passe

    func readPassword(_ prompt: String = "Mot de passe : ") throws -> SecureBytes {
        passwordFromStdin ? try Terminal.readLineFromStdin() : try Terminal.readHidden(prompt: prompt)
    }

    /// Nouveau mot de passe : saisi deux fois au terminal, longueur minimale.
    func readNewPassword() throws -> SecureBytes {
        let first = try readPassword("Nouveau mot de passe : ")
        if !passwordFromStdin {
            let second = try readPassword("Confirme le mot de passe : ")
            guard first.constantTimeEquals(second) else { throw CLIError.passwordsDiffer }
        }
        // Longueur en caractères Unicode (octets de continuation UTF-8 exclus).
        let characters = first.withUnsafeBytes { $0.filter { $0 & 0xC0 != 0x80 }.count }
        guard characters >= Self.minimumPasswordLength else {
            throw CLIError.passwordTooShort(Self.minimumPasswordLength)
        }
        if characters < 12 {
            Terminal.printError("Attention : un mot de passe de moins de 12 caractères est faible. Une phrase de plusieurs mots est préférable.")
        }
        return first
    }

    func kdfParameters(_ args: Arguments) throws -> Argon2idParameters {
        var parameters = Argon2idParameters.recommended
        if let ops = try args.integer("ops") { parameters.opsLimit = ops }
        if let mib = try args.integer("mem-mib") { parameters.memLimitBytes = mib * 1024 * 1024 }
        return parameters
    }

    func vaultURL(_ path: String) -> URL {
        URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
    }

    func openVault(_ args: Arguments) throws -> Vault {
        let url = vaultURL(try args.positional(0, "chemin du coffre"))
        return try Vault.open(at: url, password: try readPassword())
    }

    // MARK: - Commandes

    func create(_ args: Arguments) throws {
        try args.expectPositionals(1)
        let url = vaultURL(try args.positional(0, "chemin du coffre"))
        let parameters = try kdfParameters(args)
        let password = try readNewPassword()
        Terminal.printError("Création du coffre (dérivation de la clé en cours)…")
        let (vault, recoveryKey) = try Vault.create(at: url, password: password, parameters: parameters)
        defer { vault.lock() }

        print("""

        Coffre créé : \(url.path)

        ┌─ CLÉ DE RÉCUPÉRATION, affichée une seule fois ─────────────────────
        │
        │  Clé de récupération : \(recoveryKey.displayString())
        │
        │  Note-la sur papier ou imprime-la, et range-la hors de ton Mac.
        │  Elle seule permet de rouvrir le coffre si tu oublies ton mot de
        │  passe. Sans elle, un mot de passe perdu = données perdues,
        │  définitivement : personne ne peut les récupérer.
        └────────────────────────────────────────────────────────────────────

        """)
        if !passwordFromStdin && Terminal.stdinIsTerminal {
            _ = Terminal.confirm("As-tu noté la clé de récupération ?")
        }
    }

    func add(_ args: Arguments) throws {
        try args.expectPositionals(2)
        let path = try args.positional(1, "fichier à ajouter")
        let fileURL = vaultURL(path)
        let kind = try kindOption(args) ?? .document
        let name = args.value("name") ?? fileURL.lastPathComponent

        let descriptor = open(fileURL.path, O_RDONLY | O_CLOEXEC)
        guard descriptor >= 0 else { throw LockError.io(errno) }
        defer { close(descriptor) }

        let vault = try openVault(args)
        defer { vault.lock() }
        let item = try vault.add(
            from: FileDescriptorSource(descriptor: descriptor),
            kind: kind, name: name, tags: args.allValues("tag"),
            originalFilename: fileURL.lastPathComponent
        )
        print("Ajouté : \(item.name) [\(shortID(item))], \(formatSize(item.size))")
        Terminal.printError("""
            Rappel : le fichier d'origine est toujours sur le disque, en clair.
            Supprime-le toi-même si nécessaire (sur un SSD, l'effacement n'est pas garanti : garde FileVault activé).
            """)
    }

    func addSecret(_ args: Arguments) throws {
        try args.expectPositionals(1)
        guard let name = args.value("name") else { throw CLIError.usage("--name est obligatoire.") }
        let vault = try openVault(args)
        defer { vault.lock() }
        let item: VaultItem
        if Terminal.stdinIsTerminal {
            // Saisie masquée d'une ligne : le secret ne passe ni par un fichier
            // ni par l'historique du shell.
            let secret = try Terminal.readHidden(prompt: "Secret (saisie masquée) : ")
            item = try vault.add(from: SecureBytesSource(secret), kind: .secret, name: name, tags: args.allValues("tag"))
        } else {
            // Entrée redirigée (contenu d'un fichier .env, clé SSH…).
            item = try vault.add(from: FileDescriptorSource(descriptor: STDIN_FILENO), kind: .secret,
                                 name: name, tags: args.allValues("tag"))
        }
        print("Secret ajouté : \(item.name) [\(shortID(item))]")
    }

    func addNote(_ args: Arguments) throws {
        try args.expectPositionals(1)
        guard let name = args.value("name") else { throw CLIError.usage("--name est obligatoire.") }
        let vault = try openVault(args)
        defer { vault.lock() }
        if Terminal.stdinIsTerminal {
            Terminal.printError("Saisis la note, puis Ctrl-D sur une ligne vide pour terminer :")
        }
        let item = try vault.add(from: FileDescriptorSource(descriptor: STDIN_FILENO), kind: .note,
                                 name: name, tags: args.allValues("tag"))
        print("Note ajoutée : \(item.name) [\(shortID(item))], \(formatSize(item.size))")
    }

    func list(_ args: Arguments) throws {
        try args.expectPositionals(1)
        let kind = try kindOption(args)
        let tag = args.value("tag")
        let vault = try openVault(args)
        defer { vault.lock() }
        let items = vault.items
            .filter { kind == nil || $0.kind == kind }
            .filter { tag == nil || $0.tags.contains(tag!) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        guard !items.isEmpty else {
            print("Aucun élément.")
            return
        }
        print(pad("ID", 9) + pad("TYPE", 10) + pad("TAILLE", 11) + pad("MODIFIÉ", 18) + "NOM")
        for item in items {
            let tags = item.tags.isEmpty ? "" : "  #" + item.tags.joined(separator: " #")
            print(pad(shortID(item), 9) + pad(item.kind.label, 10) + pad(formatSize(item.size), 11)
                  + pad(formatDate(item.modified), 18) + item.name + tags)
        }
        print("\(items.count) élément(s).")
    }

    func extract(_ args: Arguments) throws {
        try args.expectPositionals(2)
        let query = try args.positional(1, "élément (nom ou identifiant)")
        let output = args.value("out")
        let vault = try openVault(args)
        defer { vault.lock() }
        let item = try vault.find(query)
        switch output {
        case nil, "-"?:
            try vault.extract(item, to: FileDescriptorSink(descriptor: STDOUT_FILENO))
        case let path?:
            let url = vaultURL(path)
            try vault.extract(item, toNewFileAt: url)
            Terminal.printError("Écrit en clair : \(url.path) (permissions 0600). Pense à le supprimer après usage.")
        }
    }

    func remove(_ args: Arguments) throws {
        try args.expectPositionals(2)
        let query = try args.positional(1, "élément (nom ou identifiant)")
        let vault = try openVault(args)
        defer { vault.lock() }
        let item = try vault.find(query)
        if !args.flag("yes") {
            guard !passwordFromStdin, Terminal.confirm("Supprimer « \(item.name) » du coffre ?") else {
                throw CLIError.cancelled
            }
        }
        try vault.remove(item)
        print("Supprimé : \(item.name)")
    }

    func check(_ args: Arguments) throws {
        try args.expectPositionals(1)
        let vault = try openVault(args)
        defer { vault.lock() }
        let report = try vault.check()
        print("\(report.checkedItems) élément(s) vérifié(s).")
        for item in report.missing { print("MANQUANT  \(item.name) [\(shortID(item))]") }
        for item in report.corrupted { print("ALTÉRÉ    \(item.name) [\(shortID(item))]") }
        for path in report.orphans { print("ORPHELIN  \(path) (fichier chiffré absent de l'index)") }
        for path in report.temporaryFiles { print("TEMPORAIRE \(path) (écriture interrompue)") }
        if report.isHealthy {
            print("Coffre intact.")
        } else {
            throw CLIError.checkFailed
        }
    }

    func passwd(_ args: Arguments) throws {
        try args.expectPositionals(1)
        let vault = try openVault(args)
        defer { vault.lock() }
        let parameters = try kdfParameters(args)
        let newPassword = try readNewPassword()
        try vault.changePassword(to: newPassword, parameters: parameters)
        print("Mot de passe changé. La clé de récupération reste valable.")
    }

    func backup(_ args: Arguments) throws {
        try args.expectPositionals(1)
        guard let out = args.value("out") else { throw CLIError.usage("--out <fichier.lockbackup> est obligatoire") }
        let vault = try openVault(args)
        defer { vault.lock() }
        let destination = vaultURL(out)
        try VaultBackup.write(vault, toNewFileAt: destination)
        print("Sauvegarde chiffrée écrite : \(destination.path)")
    }

    func restore(_ args: Arguments) throws {
        try args.expectPositionals(2)
        let backupURL = vaultURL(try args.positional(0, "fichier de sauvegarde"))
        let destination = vaultURL(try args.positional(1, "dossier du coffre restauré"))
        if args.flag("recovery") {
            let typed = try readPassword("Clé de récupération : ")
            let text = typed.withUnsafeBytes { String(decoding: $0, as: UTF8.self) }
            try VaultBackup.restore(from: backupURL, to: destination, recoveryKey: try RecoveryKey(parsing: text))
        } else {
            try VaultBackup.restore(from: backupURL, to: destination, password: try readPassword())
        }
        print("Coffre restauré et vérifié : \(destination.path)")
    }

    func newRecoveryKey(_ args: Arguments) throws {
        try args.expectPositionals(1)
        let vault = try openVault(args)
        defer { vault.lock() }
        let recoveryKey = try vault.regenerateRecoveryKey()
        print("""

        ┌─ NOUVELLE CLÉ DE RÉCUPÉRATION, affichée une seule fois ────────────
        │
        │  Clé de récupération : \(recoveryKey.displayString())
        │
        │  L'ancienne clé ne fonctionne plus. Note celle-ci sur papier et
        │  range-la hors de ton Mac. Sans elle, un mot de passe perdu =
        │  données perdues, définitivement.
        └────────────────────────────────────────────────────────────────────

        """)
    }

    func recover(_ args: Arguments) throws {
        try args.expectPositionals(1)
        let url = vaultURL(try args.positional(0, "chemin du coffre"))
        let parameters = try kdfParameters(args)
        let typed = try readPassword("Clé de récupération : ")
        let text = typed.withUnsafeBytes { String(decoding: $0, as: UTF8.self) }
        let recoveryKey = try RecoveryKey(parsing: text)
        let vault = try Vault.open(at: url, recoveryKey: recoveryKey)
        defer { vault.lock() }
        let newPassword = try readNewPassword()
        try vault.changePassword(to: newPassword, parameters: parameters)
        print("Coffre rouvert avec la clé de récupération ; nouveau mot de passe enregistré.")
    }

    func benchmark(_ args: Arguments) throws {
        try args.expectPositionals(0)
        let candidates: [(String, Argon2idParameters)] = [
            ("interactif (2 passes, 64 Mio)", .init(opsLimit: 2, memLimitBytes: 64 << 20)),
            ("modéré (3 passes, 256 Mio)", .init(opsLimit: 3, memLimitBytes: 256 << 20)),
            ("recommandé (4 passes, 1 Gio)", .recommended),
        ]
        print("Durée d'une dérivation Argon2id sur cette machine :")
        for (label, parameters) in candidates {
            let seconds = try parameters.measure()
            print("  \(pad(label, 32)) \(String(format: "%.2f", seconds)) s")
        }
        print("Objectif : environ 1 s. Ajuste avec --ops et --mem-mib à la création.")
    }

    // MARK: - Utilitaires

    private func kindOption(_ args: Arguments) throws -> ItemKind? {
        guard let text = args.value("kind") else { return nil }
        guard let kind = ItemKind(rawValue: text) else {
            throw CLIError.usage("--kind attend document, secret ou note.")
        }
        return kind
    }

    private func shortID(_ item: VaultItem) -> String { String(item.id.prefix(8)) }

    private func pad(_ text: String, _ width: Int) -> String {
        text.count >= width ? text + " " : text + String(repeating: " ", count: width - text.count)
    }

    /// Taille lisible en unités décimales (o, ko, Mo, Go), virgule décimale.
    private func formatSize(_ size: Int64) -> String {
        if size < 1000 { return "\(size) o" }
        var value = Double(size)
        for unit in ["ko", "Mo", "Go", "To"] {
            value /= 1000
            if value < 1000 || unit == "To" {
                return String(format: "%.1f", value).replacingOccurrences(of: ".", with: ",") + " " + unit
            }
        }
        return "\(size) o"
    }

    private func formatDate(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "fr_FR")
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter.string(from: date)
    }
}
