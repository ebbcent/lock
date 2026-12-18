import Foundation

/// Un champ d'une fiche de secret (identifiant, mot de passe, clé API…).
public struct SecretField: Codable, Equatable, Identifiable {
    public var id: UUID
    public var label: String
    public var value: String
    /// Valeur masquée par défaut dans l'interface.
    public var isConcealed: Bool

    public init(id: UUID = UUID(), label: String, value: String = "", isConcealed: Bool = true) {
        self.id = id
        self.label = label
        self.value = value
        self.isConcealed = isConcealed
    }
}

/// Fiche de secret : une liste de champs, stockée chiffrée en JSON dans le coffre.
///
/// Limite : les valeurs sont des `String` Swift, qui ne peuvent pas être
/// effacées de la mémoire de façon fiable (voir THREAT_MODEL.md).
public struct SecretRecord: Codable, Equatable {
    public static let currentFormatVersion = 1
    public var formatVersion: Int
    public var fields: [SecretField]

    public init(fields: [SecretField]) {
        self.formatVersion = Self.currentFormatVersion
        self.fields = fields
    }

    /// Modèles proposés à la création d'un secret.
    public enum Template: String, CaseIterable, Identifiable {
        case login, apiKey, recoveryPhrase, twoFactor, sshKey, custom

        public var id: String { rawValue }

        public var label: String {
            switch self {
            case .login: return "Identifiant et mot de passe"
            case .apiKey: return "Clé API"
            case .recoveryPhrase: return "Phrase de récupération"
            case .twoFactor: return "Code 2FA (clé secrète)"
            case .sshKey: return "Clé SSH"
            case .custom: return "Libre"
            }
        }

        public func makeRecord() -> SecretRecord {
            switch self {
            case .login:
                return SecretRecord(fields: [
                    SecretField(label: "Identifiant", isConcealed: false),
                    SecretField(label: "Mot de passe"),
                    SecretField(label: "Site", isConcealed: false),
                ])
            case .apiKey:
                return SecretRecord(fields: [SecretField(label: "Clé API"), SecretField(label: "Service", isConcealed: false)])
            case .recoveryPhrase:
                return SecretRecord(fields: [SecretField(label: "Phrase de récupération"), SecretField(label: "Portefeuille", isConcealed: false)])
            case .twoFactor:
                return SecretRecord(fields: [SecretField(label: "Clé secrète 2FA"), SecretField(label: "Codes de secours")])
            case .sshKey:
                return SecretRecord(fields: [SecretField(label: "Clé privée"), SecretField(label: "Clé publique", isConcealed: false)])
            case .custom:
                return SecretRecord(fields: [SecretField(label: "Secret")])
            }
        }
    }

    /// JSON chiffrable, en mémoire protégée.
    public func encoded() throws -> SecureBytes {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        var json = try encoder.encode(self)
        defer { json.resetBytes(in: 0..<json.count) }
        return SecureBytes(copying: json)
    }

    /// Lit une fiche. Un secret qui n'est pas une fiche JSON (par exemple ajouté
    /// avec `lock add-secret`) devient une fiche à un seul champ « Secret ».
    public static func decode(_ bytes: SecureBytes) -> SecretRecord {
        var json = bytes.withUnsafeBytes { Data($0) }
        defer { json.resetBytes(in: 0..<json.count) }
        if let record = try? JSONDecoder().decode(SecretRecord.self, from: json),
           record.formatVersion == currentFormatVersion {
            return record
        }
        var text = String(decoding: json, as: UTF8.self)
        if text.hasSuffix("\n") { text.removeLast() }
        return SecretRecord(fields: [SecretField(label: "Secret", value: text)])
    }
}

/// Estimation simple de la solidité d'un mot de passe, pour guider la saisie.
/// Ce n'est pas une mesure cryptographique.
public enum PasswordStrength: Int, Comparable {
    case tooShort, weak, fair, strong

    public static let minimumLength = 8

    public static func evaluate(_ password: String) -> PasswordStrength {
        let length = password.count
        guard length >= minimumLength else { return .tooShort }
        var classes = 0
        if password.contains(where: { $0.isLowercase }) { classes += 1 }
        if password.contains(where: { $0.isUppercase }) { classes += 1 }
        if password.contains(where: { $0.isNumber }) { classes += 1 }
        if password.contains(where: { !$0.isLetter && !$0.isNumber }) { classes += 1 }
        let words = password.split(whereSeparator: { $0 == " " || $0 == "-" }).count
        if length >= 20 || (length >= 16 && (classes >= 2 || words >= 4)) { return .strong }
        if length >= 12 && classes >= 2 { return .fair }
        return .weak
    }

    public var label: String {
        switch self {
        case .tooShort: return "Trop court (\(Self.minimumLength) caractères au minimum)"
        case .weak: return "Faible"
        case .fair: return "Correct"
        case .strong: return "Solide"
        }
    }

    public static func < (lhs: PasswordStrength, rhs: PasswordStrength) -> Bool { lhs.rawValue < rhs.rawValue }
}
