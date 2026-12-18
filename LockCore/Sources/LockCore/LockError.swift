import Foundation

/// Erreurs du noyau. Les messages sont destinés à l'utilisateur final.
public enum LockError: Error, Equatable {
    /// Mot de passe incorrect, ou en-tête du coffre modifié : les deux cas sont
    /// indiscernables sans la clé, c'est une propriété voulue.
    case wrongPasswordOrTampered
    /// Clé de récupération incorrecte, ou en-tête du coffre modifié.
    case wrongRecoveryKeyOrTampered
    /// La vérification d'intégrité a échoué : données altérées ou mauvaise clé.
    case authenticationFailed
    /// Le fichier chiffré a été tronqué (fin manquante).
    case truncated
    /// Des octets inattendus suivent la fin authentifiée du fichier.
    case trailingData
    /// Le fichier n'a pas le format attendu.
    case invalidFormat(String)
    /// Version de format inconnue (créée par une version plus récente de l'app ?).
    case unsupportedVersion(Int)
    /// Paramètres hors des bornes acceptées.
    case unsupportedParameters(String)
    /// La dérivation de clé a échoué (souvent : mémoire insuffisante pour Argon2id).
    case keyDerivationFailed
    /// La clé de récupération saisie est mal formée (faute de frappe ?).
    case invalidRecoveryKey
    /// Erreur d'entrée-sortie (code errno).
    case io(Int32)
}

extension LockError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .wrongPasswordOrTampered:
            return "Mot de passe incorrect, ou en-tête du coffre modifié."
        case .wrongRecoveryKeyOrTampered:
            return "Clé de récupération incorrecte, ou en-tête du coffre modifié."
        case .authenticationFailed:
            return "Fichier altéré ou corrompu : son contenu a été refusé."
        case .truncated:
            return "Fichier incomplet (tronqué) : son contenu a été refusé."
        case .trailingData:
            return "Données inattendues en fin de fichier : son contenu a été refusé."
        case .invalidFormat(let detail):
            return "Format de fichier non reconnu (\(detail))."
        case .unsupportedVersion(let version):
            return "Version de format \(version) non prise en charge."
        case .unsupportedParameters(let detail):
            return "Paramètres non pris en charge (\(detail))."
        case .keyDerivationFailed:
            return "La dérivation de la clé a échoué (mémoire insuffisante ?)."
        case .invalidRecoveryKey:
            return "Clé de récupération mal formée : vérifie la saisie."
        case .io(let code):
            return "Erreur d'entrée-sortie (code \(code))."
        }
    }
}
