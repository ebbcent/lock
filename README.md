# lock

Coffre-fort local et chiffré pour macOS, pour un usage personnel : documents, secrets
(clés API, fichiers `.env`, clés SSH, phrases de récupération, codes 2FA) et notes.
Aucun compte, aucun cloud, aucune connexion réseau.

> **État : étape 4 sur 4, sans Touch ID.** Noyau cryptographique, outil en ligne de commande
> `lock` et application macOS : verrouillage automatique, sauvegarde chiffrée du coffre entier,
> nouvelle clé de récupération, réglage automatique d'Argon2id, icône. Touch ID attend une vraie
> signature Apple (voir DECISIONS.md, D17).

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
    Backup.swift           Sauvegarde du coffre entier (.lockbackup) et restauration vérifiée
    VaultIndex.swift       Éléments du coffre (documents, secrets, notes)
    FileSystem.swift       Écritures atomiques, verrou du dossier
  Sources/LockCLI/         Outil en ligne de commande `lock`
  Tests/LockCoreTests/     Vecteurs connus, altérations, troncatures, nonces, coffre
  Scripts/cli-e2e.sh       Tests de bout en bout de l'outil
App/                       Application macOS (SwiftUI), décrite par App/project.yml (XcodeGen)
  LockApp/AppModel.swift   État de l'app ; toutes les opérations du coffre hors du fil principal
  LockApp/Views/           Écrans : accueil, création, clé de récupération, déverrouillage, coffre
  LockApp/Support/         Verrouillage automatique, presse-papiers temporaire, captures et tests de démonstration
  LockApp/Assets.xcassets  Icône de l'app, produite par App/Scripts/make-icon.py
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

Aucune autre dépendance, aucune télémétrie. [XcodeGen](https://github.com/yonaskolb/XcodeGen)
sert seulement à générer le projet Xcode sur la machine de compilation : il n'est pas embarqué
dans l'app.

## Compiler et tester

Prérequis : macOS 14 ou plus récent, Xcode 16 ou plus récent.

```bash
cd LockCore
```

```bash
swift test
```

Les tests tournent aussi automatiquement sur GitHub Actions (macOS) à chaque poussée.

## Application macOS

L'app est compilée sur GitHub Actions (macOS 15, avec Xcode 26 et son SDK) à chaque poussée. Le job `app`
publie deux artefacts : **Lock-app** (`Lock.zip`, l'app prête à lancer) et **captures-ecran**
(captures prises automatiquement avec des données fictives).

Installer l'app compilée par GitHub :

1. Ouvre l'onglet *Actions* du dépôt, choisis la dernière exécution réussie et télécharge
   l'artefact **Lock-app**, puis décompresse `Lock.zip` et range `Lock.app` dans *Applications*.
2. L'app n'est signée qu'*ad hoc* (pas de compte développeur Apple) : au premier lancement,
   macOS refuse de l'ouvrir. Va dans *Réglages Système > Confidentialité et sécurité* et clique
   sur *Ouvrir quand même*. Autre solution, dans le Terminal :

```bash
xattr -dr com.apple.quarantine /Applications/Lock.app
```

Compiler soi-même, avec Xcode et XcodeGen installés :

```bash
cd App && xcodegen generate && open LockApp.xcodeproj
```

Ce que fait l'app : créer ou ouvrir un coffre, afficher la clé de récupération une seule fois
(avec impression possible), ajouter des documents (bouton ou glisser-déposer), des secrets
(modèles : identifiant, clé API, phrase de récupération, 2FA, clé SSH, libre) et des notes ;
rechercher, trier, étiqueter ; afficher un aperçu des images, PDF et textes **en mémoire**
seulement ; copier un secret dans le presse-papiers (effacé après 30 secondes, jamais envoyé
aux autres appareils) ; exporter un élément ; vérifier l'intégrité du coffre ; changer le mot de
passe ou le réinitialiser avec la clé de récupération.

Étape 4 :

- **Verrouillage automatique** après inactivité dans l'app (5 minutes par défaut, réglable dans
  *Lock > Réglages…*, ⌘,), et toujours à la mise en veille, au verrouillage de la session, à
  l'économiseur d'écran, au changement d'utilisateur et à la fermeture de la fenêtre.
- **Sauvegarde du coffre entier** : menu *Coffre > Exporter une sauvegarde chiffrée…* (⇧⌘E)
  crée un seul fichier `.lockbackup`, chiffré et authentifié. *Restaurer une sauvegarde…* (menu
  Coffre, écran d'accueil ou de déverrouillage) recrée un coffre dans un **nouveau** dossier, le
  vérifie en entier, puis propose de l'ouvrir. Une sauvegarde s'ouvre avec le mot de passe ou la
  clé de récupération valables **au moment où elle a été faite**.
- **Nouvelle clé de récupération** : menu *Coffre > Nouvelle clé de récupération…* ; l'ancienne
  ne fonctionne plus sur le coffre (mais toujours sur les sauvegardes antérieures).
- **Réglage d'Argon2id pour ton Mac** : à la création du coffre et à chaque changement de mot
  de passe, l'app mesure ton Mac et garde le réglage le plus fort qui tient en 2 secondes
  environ (1 Gio et 4 passes au mieux, jamais moins de 256 Mio et 3 passes). Le réglage retenu
  est visible dans les Réglages.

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

```bash
lock backup ~/Coffres/Perso.vault --out ~/Sauvegardes/perso.lockbackup
```

```bash
lock restore ~/Sauvegardes/perso.lockbackup ~/Coffres/Perso-restaure.vault
```

`lock help` liste toutes les commandes : `add-note`, `remove`, `check`, `passwd`,
`recover`, `new-recovery-key`, `backup`, `restore` et `benchmark`. Le mot de passe est
toujours demandé de façon masquée.

## Limites connues

- Le mot de passe perdu sans la clé de récupération, ce sont des données perdues : il n'existe aucune porte dérobée.
- L'effacement de la mémoire n'est garanti que pour les tampons de libsodium (voir THREAT_MODEL.md).
- Le nombre de fichiers et leurs tailles approximatives restent visibles sans la clé.
- `lock add` laisse le fichier d'origine en clair sur le disque, et `lock extract --out` écrit un fichier en clair : à supprimer toi-même.
- Une ancienne version du coffre remise en place (retour en arrière) n'est pas détectée.
- L'app n'est pas signée par un compte développeur Apple ni notarisée (voir « Application macOS »).
- Pas de Touch ID : il demande une signature par un compte développeur Apple (DECISIONS.md, D17).
- L'inactivité est mesurée dans l'app : lire un document sans toucher ni clavier ni souris pendant le délai choisi verrouille aussi le coffre.
