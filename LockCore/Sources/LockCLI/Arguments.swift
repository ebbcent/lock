import Foundation

/// Erreurs propres à l'outil en ligne de commande.
enum CLIError: Error, LocalizedError {
    case usage(String)
    case noTerminal
    case inputTooLong
    case passwordsDiffer
    case passwordTooShort(Int)
    case cancelled
    case checkFailed

    var errorDescription: String? {
        switch self {
        case .usage(let message): return message
        case .noTerminal: return "Aucun terminal disponible pour la saisie masquée."
        case .inputTooLong: return "Saisie trop longue."
        case .passwordsDiffer: return "Les deux saisies ne correspondent pas."
        case .passwordTooShort(let minimum): return "Mot de passe trop court (\(minimum) caractères au minimum)."
        case .cancelled: return "Opération annulée."
        case .checkFailed: return "Le coffre présente des problèmes (voir ci-dessus)."
        }
    }
}

/// Analyse minimale des arguments : positionnels, options à valeur, drapeaux.
/// Toute option inconnue est refusée, pour éviter qu'une faute de frappe
/// passe inaperçue.
struct Arguments {
    private(set) var positionals: [String] = []
    private var values: [String: [String]] = [:]
    private var flags: Set<String> = []

    init(_ arguments: [String], valueOptions: Set<String>, flagOptions: Set<String>) throws {
        var iterator = arguments.makeIterator()
        var onlyPositionals = false
        while let argument = iterator.next() {
            if onlyPositionals || !argument.hasPrefix("--") || argument == "-" {
                positionals.append(argument)
            } else if argument == "--" {
                onlyPositionals = true
            } else {
                let name = String(argument.dropFirst(2))
                if flagOptions.contains(name) {
                    flags.insert(name)
                } else if valueOptions.contains(name) {
                    guard let value = iterator.next() else {
                        throw CLIError.usage("L'option --\(name) attend une valeur.")
                    }
                    values[name, default: []].append(value)
                } else {
                    throw CLIError.usage("Option inconnue : --\(name)")
                }
            }
        }
    }

    func value(_ name: String) -> String? { values[name]?.last }
    func allValues(_ name: String) -> [String] { values[name] ?? [] }
    func flag(_ name: String) -> Bool { flags.contains(name) }

    func positional(_ index: Int, _ description: String) throws -> String {
        guard index < positionals.count else { throw CLIError.usage("Argument manquant : \(description).") }
        return positionals[index]
    }

    func expectPositionals(_ count: Int) throws {
        guard positionals.count <= count else {
            throw CLIError.usage("Argument en trop : \(positionals[count])")
        }
    }

    func integer(_ name: String) throws -> UInt64? {
        guard let text = value(name) else { return nil }
        guard let number = UInt64(text) else { throw CLIError.usage("--\(name) attend un nombre entier.") }
        return number
    }
}
