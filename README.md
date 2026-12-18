# lock

Coffre-fort local et chiffré pour macOS, pour un usage personnel : documents, secrets
(clés API, fichiers `.env`, clés SSH, phrases de récupération, codes 2FA) et notes.
Aucun compte, aucun cloud, aucune connexion réseau.

> **État : étape 1 sur 4.** Seul le noyau cryptographique (`LockCore`) existe.
> Il n'y a encore ni outil en ligne de commande ni application.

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
  Tests/LockCoreTests/     Vecteurs connus, altérations, troncatures, nonces
```

Coffre prévu (étape 2) : un dossier contenant l'en-tête (`header.json`, sans secret), un index
chiffré et un fichier chiffré par élément, nommé par un identifiant aléatoire.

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

## Limites connues

- Le mot de passe perdu sans la clé de récupération, ce sont des données perdues : il n'existe aucune porte dérobée.
- L'effacement de la mémoire n'est garanti que pour les tampons de libsodium (voir THREAT_MODEL.md).
- Le nombre de fichiers et leurs tailles approximatives restent visibles sans la clé.
