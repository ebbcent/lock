import Foundation
import LockCore
#if canImport(Darwin)
import Darwin
#endif

let usage = """
lock : coffre-fort local et chiffré

Utilisation :
  lock create <coffre> [--ops N] [--mem-mib M]   Crée un coffre (affiche la clé de récupération une fois)
  lock add <coffre> <fichier> [--name N] [--tag T]... [--kind document|secret|note]
  lock add-secret <coffre> --name N [--tag T]...  Secret saisi masqué (ou lu sur l'entrée standard)
  lock add-note <coffre> --name N [--tag T]...    Note lue sur l'entrée standard
  lock list <coffre> [--kind K] [--tag T]
  lock extract <coffre> <élément> [--out fichier|-]
  lock remove <coffre> <élément> [--yes]
  lock check <coffre>                             Vérifie l'intégrité de tout le coffre
  lock passwd <coffre> [--ops N] [--mem-mib M]    Change le mot de passe
  lock recover <coffre>                           Rouvre avec la clé de récupération
  lock new-recovery-key <coffre>                  Remplace la clé de récupération (l'ancienne ne marche plus)
  lock backup <coffre> --out <fichier>            Sauvegarde chiffrée du coffre entier (.lockbackup)
  lock restore <fichier> <nouveau coffre> [--recovery]   Restaure et vérifie une sauvegarde
  lock benchmark                                  Mesure Argon2id sur cette machine

<élément> : nom exact, ou début de l'identifiant (4 caractères au moins).
Le mot de passe est toujours demandé de façon masquée, jamais en argument.

--password-stdin : lit le mot de passe sur la première ligne de l'entrée
standard. Réservé aux tests automatisés : à éviter au quotidien.
"""

let commonFlags: Set<String> = ["password-stdin"]

/// Options acceptées par chaque commande.
let commandTable: [String: (values: Set<String>, flags: Set<String>, run: (Commands, Arguments) throws -> Void)] = [
    "create": (["ops", "mem-mib"], [], { try $0.create($1) }),
    "add": (["name", "tag", "kind"], [], { try $0.add($1) }),
    "add-secret": (["name", "tag"], [], { try $0.addSecret($1) }),
    "add-note": (["name", "tag"], [], { try $0.addNote($1) }),
    "list": (["kind", "tag"], [], { try $0.list($1) }),
    "extract": (["out"], [], { try $0.extract($1) }),
    "remove": ([], ["yes"], { try $0.remove($1) }),
    "check": ([], [], { try $0.check($1) }),
    "passwd": (["ops", "mem-mib"], [], { try $0.passwd($1) }),
    "recover": (["ops", "mem-mib"], [], { try $0.recover($1) }),
    "benchmark": ([], [], { try $0.benchmark($1) }),
    "backup": (["out"], [], { try $0.backup($1) }),
    "restore": ([], ["recovery"], { try $0.restore($1) }),
    "new-recovery-key": ([], [], { try $0.newRecoveryKey($1) }),
]

func run() -> Int32 {
    var arguments = Array(CommandLine.arguments.dropFirst())
    guard let command = arguments.first else {
        print(usage)
        return 2
    }
    arguments.removeFirst()
    if ["help", "--help", "-h", "aide"].contains(command) {
        print(usage)
        return 0
    }
    guard let entry = commandTable[command] else {
        Terminal.printError("Commande inconnue : \(command)\n\n\(usage)")
        return 2
    }
    do {
        let parsed = try Arguments(arguments, valueOptions: entry.values, flagOptions: entry.flags.union(commonFlags))
        try entry.run(Commands(passwordFromStdin: parsed.flag("password-stdin")), parsed)
        return 0
    } catch let error as CLIError {
        Terminal.printError("Erreur : \(error.localizedDescription)")
        if case .usage(_) = error { return 2 }
        return 1
    } catch {
        Terminal.printError("Erreur : \(error.localizedDescription)")
        return 1
    }
}

exit(run())
