# lock

Coffre-fort local et chiffré pour macOS, pour un usage personnel : documents, secrets
(clés API, fichiers `.env`, clés SSH, phrases de récupération, codes 2FA) et notes.
Aucun compte, aucun cloud, aucune connexion réseau.

> **État : étape 2 sur 4.** Le noyau cryptographique et l'outil en ligne de commande
> `lock` fonctionnent. L'application macOS (SwiftUI) est l'étape 3.

## Architecture

```
LockCore/                  Paquet Swift : noyau cryptographique, testable avec `swift test`
  Sources/LockCore/
    SecureBytes.swift      Mémoire protégée (sodium_malloc), effacée à la libération
    KeyDerivation.swift    Argon2id (mot de passe) et HKDF-SHA256 (sous-clés)
    AEAD.swift             XChaCha20-Poly1305 pour les petits blocs (clé enveloppée, index)
    FileCipher.swift       Chiffrement des fichiers par blocs (secretstream)
    VaultKeyring.swift     En-tête du coffre, clé maître, mot de passe, récupération
    RecoveryKey.swift      Clé de récupération affichable (base32 avec contrôle)
    ByteStreams.swift      Lecture et écriture par descripteur de fichier, sans copie intermédiaire
    Vault.swift            Coffre : dossier, index chiffré, ajout, extraction, suppression, vérification
    VaultIndex.swift       Éléments du coffre (documents, secrets, notes)
    FileSystem.swift       Écritures atomiques, verrou du dossier
  Sources/LockCLI/         Outil en ligne de commande `lock`
  Tests/LockCoreTests/     Vecteurs connus, altérations, troncatures, nonces, coffre
  Scripts/cli-e2e.sh       Tests de bout en bout de l'outil
```

Un coffre est un dossier `Nom.vault/` : un en-tête sans secret (`header.json`), un index
chiffré (`index.enc`) et un fichier chiffré par élément (`objects/`), nommé par un identifiant
aléatoire.

Détails et justifications : [DECISIONS.md](DECISIONS.md). Ce qui est protégé et ce qui ne
l'est pas : [THREAT_MODEL.md](THREAT_MODEL.md).

## Dépendances

| Dépendance | Rôle | Justification |
|---|---|---|
| libsodium 1.0.22, via [swift-sodium](https://github.com/jedisct1/swift-sodium), figé sur un commit | Toute la cryptographie | CryptoKit ne fournit pas Argon2id ; voir DECISIONS.md, D1 et D2 |

Aucune autre dépendance, aucune télémétrie.

## Compiler et tester

Prérequis : macOS 14 ou plus récent, Xcode 16 ou plus récent.

```bash
cd LockCore
```

```bash
swift test
```

Les tests tournent aussi automatiquement sur GitHub Actions (macOS) à chaque poussée.

## Outil en ligne de commande

```bash
cd LockCore && swift build -c release --product lock
```

L'exécutable se trouve ensuite dans `LockCore/.build/release/lock`. Exemples :

```bash
lock create ~/Coffres/Perso.vault
```

```bash
lock add ~/Coffres/Perso.vault ~/Documents/scan.pdf --name "Passeport" --tag papiers
```

```bash
lock add-secret ~/Coffres/Perso.vault --name "Clé API météo"
```

```bash
lock list ~/Coffres/Perso.vault
```

```bash
lock extract ~/Coffres/Perso.vault "Clé API météo"
```

`lock help` liste toutes les commandes : `add-note`, `remove`, `check`, `passwd`,
`recover` et `benchmark`. Le mot de passe est toujours demandé de façon masquée.

## Limites connues

- Le mot de passe perdu sans la clé de récupération, ce sont des données perdues : il n'existe aucune porte dérobée.
- L'effacement de la mémoire n'est garanti que pour les tampons de libsodium (voir THREAT_MODEL.md).
- Le nombre de fichiers et leurs tailles approximatives restent visibles sans la clé.
- `lock add` laisse le fichier d'origine en clair sur le disque, et `lock extract --out` écrit un fichier en clair : à supprimer toi-même.
- Une ancienne version du coffre remise en place (retour en arrière) n'est pas détectée.
