# Journal des décisions

Chaque entrée : la décision, ses raisons, ses limites. Les entrées ne sont pas
réécrites ; une décision qui change fait l'objet d'une nouvelle entrée.

---

## D1 — libsodium seul pour toute la cryptographie (étape 1)

**Décision.** Toute la cryptographie passe par libsodium. CryptoKit n'est pas utilisé.

**Raisons.**
- Argon2id est imposé pour la dérivation depuis le mot de passe, et CryptoKit ne le fournit pas : libsodium est donc indispensable.
- libsodium couvre aussi le reste : XChaCha20-Poly1305 (nonce de 192 bits, sans danger s'il est tiré au hasard), `secretstream` pour les gros fichiers (découpage en blocs authentifiés, troncature détectée), HKDF-SHA256 et une mémoire protégée (`sodium_malloc`, `sodium_memzero`).
- Une seule pile cryptographique à faire relire au lieu de deux.
- Touch ID et le Trousseau passent par les frameworks Security et LocalAuthentication, sans rapport avec CryptoKit.

## D2 — Intégration de libsodium par swift-sodium, figé sur un commit

**Décision.** Dépendance `https://github.com/jedisct1/swift-sodium`, figée sur le commit
`19d6edbb70bce36891993518cd399a043153007a` (23 novembre 2026). On n'utilise que son module C
`Clibsodium`, avec notre propre fine couche Swift ; l'enveloppe Swift `Sodium` du paquet n'est pas utilisée.

**Raisons.**
- Le paquet est maintenu par l'auteur de libsodium.
- Sa dernière version publiée (0.9.1, décembre 2020) embarque libsodium **1.0.18**, qui ne fournit pas HKDF. Le commit retenu embarque libsodium **1.0.22** (vérifié dans `SODIUM_VERSION_STRING` des en-têtes).
- Sur macOS, `Clibsodium` est une bibliothèque **statique** : rien à charger dynamiquement, ce qui est compatible avec App Sandbox et Hardened Runtime.

**Limite.** C'est un binaire précompilé : on fait confiance à son auteur. Option pour l'étape 4 : le reconstruire nous-mêmes depuis l'archive officielle signée de libsodium.

## D3 — Hiérarchie des clés

- **Clé maître (MK)** : 32 octets aléatoires, jamais dérivée directement du mot de passe.
- **Mot de passe** → Argon2id (sel aléatoire de 16 octets) → clé de chiffrement de clé, qui chiffre (« enveloppe ») la MK en XChaCha20-Poly1305.
- **Clé de récupération** : 32 octets aléatoires → HKDF-SHA256 → seconde clé de chiffrement de clé, qui enveloppe une seconde copie de la MK. Pas d'Argon2id ici : 256 bits d'entropie rendent la recherche exhaustive impossible.
- **Clés de travail** = HKDF-SHA256(MK, sel = identifiant du coffre, info = `lock/v1/index` ou `lock/v1/file/` + identifiant aléatoire du fichier).

**Raisons.** Changer de mot de passe ne réécrit que l'en-tête, aucun fichier n'est rechiffré, et la clé de récupération reste valable. Chaque fichier a sa propre clé (règle 3).

## D4 — Paramètres Argon2id

- Par défaut : `opsLimit = 4`, `memLimit = 1 Gio`, soit les valeurs « sensibles » de libsodium. **À calibrer sur ton Mac** (objectif : environ 1 s au déverrouillage).
- Stockés en clair dans l'en-tête, et authentifiés : les modifier fait échouer le déverrouillage.
- Bornes acceptées à la lecture : `opsLimit` ≤ 64 et `memLimit` ≤ 4 Gio, pour qu'un en-tête forgé ne puisse pas faire allouer une mémoire absurde.
- **Écart assumé** : libsodium fixe le parallélisme à 1 voie, alors que la RFC 9106 recommande 4 voies dans son premier profil. Compensé par davantage de mémoire et de passes.
- Les tests utilisent des paramètres volontairement faibles (1 passe, 8 Mio), uniquement pour rester rapides.

## D5 — Normalisation Unicode du mot de passe

Le mot de passe est converti en UTF-8 **après normalisation NFC**. Sans cela, un « é » saisi
composé ou décomposé donnerait deux mots de passe différents, et le coffre deviendrait inouvrable.

## D6 — Format d'un fichier chiffré

`"LOCKOBJ" 0x01` (magie et version) · taille de bloc (UInt32 petit-boutiste) · en-tête
`secretstream` (24 octets) · blocs de 64 Kio + 17 octets, le dernier étiqueté FINAL.
Chaque bloc est authentifié avec, en données associées, le préambule et le couple
(identifiant du coffre, identifiant du fichier). Sont détectés : l'altération, la troncature,
la permutation de blocs, l'ajout en fin de fichier et la substitution d'un fichier par un autre.

**Limite.** En déchiffrement, les blocs déjà vérifiés sont écrits avant d'atteindre la fin.
Si une erreur survient, l'appelant doit jeter la sortie. Ce point sera traité à l'étape 2.

## D7 — En-tête du coffre

JSON lisible, sans aucun secret. Les données associées de chaque copie enveloppée sont une
sérialisation **binaire déterministe** (préfixes de longueur), car le JSON n'est pas canonique.
La copie liée au mot de passe couvre la version, l'identifiant du coffre, l'algorithme, les
paramètres et le sel. La copie liée à la clé de récupération couvre la version et l'identifiant,
mais pas les paramètres du mot de passe : changer de mot de passe ne l'invalide donc pas.

Un mauvais mot de passe et un en-tête modifié sont **indiscernables** sans la clé : le message
dit « mot de passe incorrect, ou en-tête du coffre modifié ».

## D8 — Clé de récupération affichable

Base32 (RFC 4648) des 32 octets plus 2 octets de contrôle (début d'un BLAKE2b de la clé), en
groupes de 5 caractères (55 caractères). Le contrôle sert seulement à détecter une faute de
frappe avant le déchiffrement ; il n'apporte aucune sécurité.

## D9 — Compilation et tests sur GitHub Actions

L'environnement de développement de Claude est un conteneur Linux, sans Xcode. La compilation
et les tests tournent sur un exécuteur `macos-15` de GitHub Actions
(`.github/workflows/lockcore.yml`), avec `actions/checkout` figé par empreinte de commit et
sans aucun secret.

## Sources des vecteurs de test

| Test | Source |
|---|---|
| XChaCha20-Poly1305 | draft-irtf-cfrg-xchacha-03, annexe A.3.1 (copie dans github.com/bikeshedders/xchacha-rfc) |
| HKDF-SHA256 | RFC 5869, annexe A.1 ; libsodium `test/default/kdf_hkdf.c` et `.exp` |
| Argon2id | libsodium `test/default/pwhash_argon2id.c`, entrées 0 et 1, et `.exp`, lignes 1 et 2 |

Commit libsodium consulté : `023f833ec9e4dc4c2104ac0d45071a0add715f4d` (branche `stable`).
Les vecteurs de la RFC 9106 ne sont pas utilisés : ils font intervenir une clé secrète et des
données associées que l'API de haut niveau de libsodium n'expose pas.

---

## D10 — Organisation du coffre sur le disque (étape 2)

```
Nom.vault/
  header.json            en-tête, sans secret
  index.enc              index chiffré (noms, tags, dates, types, tailles)
  objects/<id>.enc       un fichier chiffré par élément, nommé par 32 octets aléatoires
  .metadata_never_index  demande à Spotlight de ne pas indexer le dossier
  .lock                  verrou (flock) contre deux ouvertures simultanées
```

- Dossiers en permissions 0700, fichiers en 0600.
- L'index est chiffré avec XChaCha20-Poly1305, sous la clé d'index et avec l'identifiant du coffre en données associées : l'index d'un autre coffre est refusé.
- À la lecture de l'index, chaque identifiant doit faire exactement 64 caractères hexadécimaux, puisqu'il sert à construire un chemin : ni « / » ni « .. » ne sont possibles.

## D11 — Écritures atomiques et ordre des opérations

- Chaque écriture passe par un fichier temporaire du même dossier, qui contient du contenu **déjà chiffré**, puis `F_FULLFSYNC` (sur macOS, un simple `fsync` ne garantit pas l'écriture physique) et un renommage atomique.
- **Ajout** : le contenu chiffré est écrit d'abord, l'index ensuite. Une panne laisse au pire un orphelin, que `check` signale.
- **Suppression** : l'index d'abord, le fichier ensuite. Même conséquence en cas de panne.
- **Extraction vers un fichier** : création exclusive (aucun écrasement), permissions 0600, suppression du fichier si le déchiffrement échoue. Cela traite la limite notée en D6.

## D12 — Outil en ligne de commande sans session

Chaque commande ouvre le coffre, agit, efface la clé et se termine. Aucun agent ne garde la clé
en mémoire entre deux commandes : ce serait une surface d'attaque en plus, alors que l'app
(étape 3) couvrira l'usage quotidien. En contrepartie, chaque commande redemande le mot de passe
et refait la dérivation Argon2id.

- **Saisie du mot de passe** : sur `/dev/tty`, écho désactivé, octet par octet dans une mémoire protégée, sans passer par une `String`. L'écho est rétabli en cas de Ctrl-C. Le mot de passe n'est **jamais** accepté en argument, où il serait visible dans la liste des processus.
- **`--password-stdin`** : réservé aux tests automatisés.
- **Analyseur d'arguments écrit à la main** (environ 80 lignes) plutôt que swift-argument-parser : une dépendance de moins (règle 9). Toute option inconnue est refusée.
- **Nouveau mot de passe** : 8 caractères au minimum, avertissement en dessous de 12.

## D13 — Normalisation du mot de passe déplacée dans la dérivation

La normalisation NFC (D5) est désormais appliquée dans `PasswordKDF.deriveKey`, quelle que soit
l'origine du mot de passe : octets bruts saisis au terminal, ou `String` de l'interface. Un mot de
passe entièrement ASCII est recopié sans passer par une `String` ; des octets qui ne sont pas de
l'UTF-8 valide sont gardés tels quels.

## D14 — Calibrage d'Argon2id : mesure sur GitHub, pas encore sur ton Mac

`lock benchmark` sur l'exécuteur `macos-15` de GitHub (machine virtuelle, plus lente qu'un Mac
récent) : 64 Mio / 2 passes, 0,07 s ; 256 Mio / 3 passes, 0,67 s ; **1 Gio / 4 passes, 4,57 s**.
Le réglage par défaut est conservé en attendant une mesure sur ton Mac. S'il dépasse nettement
2 secondes là aussi, on choisira un intermédiaire, par exemple 512 Mio et 3 passes.

## D15 — Application SwiftUI compilée sur GitHub, projet décrit par XcodeGen (étape 3)

Pas de Xcode sur ta machine : le projet Xcode n'est pas versionné, il est généré à partir de
`App/project.yml` par XcodeGen sur l'exécuteur `macos-15` de GitHub avec Xcode 26 (les machines
`macos-26` étaient trop souvent indisponibles), puis compilé
avec `xcodebuild`. L'app cible macOS 14 et prend l'apparence de la version de macOS installée.

- **Sandbox** avec deux droits seulement : accès aux fichiers choisis par toi, signets pour
  rouvrir le dernier coffre. **Aucun droit réseau** : la CI échoue si un droit contenant
  « network » apparaît. Hardened Runtime activé en Release (vérifié par `codesign`).
- **Signature ad hoc** : pas de compte développeur. Conséquences : avertissement de Gatekeeper
  au premier lancement, et Touch ID par le Trousseau sera peut-être impossible sans vraie
  signature (à vérifier à l'étape 4).
- **Contenu déchiffré en mémoire protégée** : `Vault.readContent` déchiffre dans un tampon
  libsodium, avec une limite (64 Mio, 50 Mo pour les aperçus) ; au-delà il faut exporter.
  Aucun aperçu Quick Look, aucune miniature, aucun fichier temporaire : les images et PDF sont
  construits en mémoire.
- **Modification d'une note ou d'un secret** : `Vault.replaceContent` rechiffre avec la même clé
  de fichier mais un en-tête secretstream aléatoire neuf (donc un nonce neuf), puis remplace
  l'objet de façon atomique.
- **Fiches de secrets** : un secret est une liste de champs (libellé, valeur, masqué ou non),
  encodée en JSON puis chiffrée comme un fichier. Un ancien secret en texte brut (ajouté par
  l'outil en ligne de commande) s'affiche comme un champ unique.
- **Presse-papiers** : copie marquée locale à la machine (`.currentHostOnly`, donc pas de
  presse-papiers universel), types « dissimulé » et « transitoire » reconnus par les
  gestionnaires d'historique, effacée après 30 secondes si elle n'a pas changé entre-temps.
- **Fenêtres** : pas de restauration d'état à la relance, exclusion des captures demandée,
  outils d'écriture et correction automatique désactivés dans les champs sensibles.
- **Captures de démonstration** : en version de développement uniquement, l'argument
  `-demo-screenshots` crée un coffre jetable avec des données fictives (dont un passeport
  « SPÉCIMEN » dessiné par le code), capture chaque écran puis supprime le coffre. Dans ce mode seulement, la fenêtre n'est pas
  exclue des captures, pour que l'outil `screencapture` du système puisse la photographier.
  Ce code est absent de la version Release.

## D16 — Étape 4 : verrouillage automatique, sauvegarde, clé de récupération, calibrage

- **Verrouillage automatique** (`App/LockApp/Support/AutoLock.swift`) : inactivité mesurée
  dans l'app (frappes, clics, défilement), délai de 1 minute à 1 heure, 5 minutes par défaut ;
  verrouillage immédiat à la mise en veille (`NSWorkspace.willSleep`, `screensDidSleep`), au
  changement d'utilisateur (`sessionDidResignActive`), au verrouillage de session et à
  l'économiseur d'écran (notifications distribuées `com.apple.screenIsLocked` et
  `com.apple.screensaver.didstart`, non documentées). Pendant l'affichage de la clé de
  récupération, l'inactivité seule ne verrouille pas (on la recopie à la main) ; les autres
  déclencheurs restent actifs. Chaque verrouillage efface la clé maître et le presse-papiers
  s'il contient une copie de l'app. Testé sur GitHub par le mode démonstration (inactivité,
  mise en veille simulée, notification de session envoyée par un autre processus).
- **Sauvegarde `.lockbackup`** (`LockCore/Sources/LockCore/Backup.swift`) : signature
  `LOCKBAK` 0x01, en-tête du coffre en clair (nécessaire pour déverrouiller), puis archive
  chiffrée par `FileCipher` avec une clé HKDF dédiée (`lock/v1/backup`) et l'en-tête entier en
  données associées. L'archive contient l'index et les fichiers déjà chiffrés : ils sont donc
  chiffrés deux fois, ce qui ne coûte presque rien et protège aussi la structure (nombre et
  tailles des fichiers). Restauration : uniquement dans un dossier qui n'existe pas, noms de
  fichiers sur liste blanche, création sans écrasement, puis vérification complète (chaque
  élément est déchiffré) avant de retirer le marqueur de restauration ; tout échec supprime le
  dossier. Le coffre restauré garde l'identifiant du coffre d'origine : c'est une copie.
- **Nouvelle clé de récupération** : seule la copie enveloppée correspondante de la clé maître
  est remplacée ; ni le mot de passe ni les fichiers ne changent.
- **Calibrage d'Argon2id** : une passe avec 1 Gio est mesurée (environ 1 seconde sur un Mac
  récent), puis la règle `Argon2idParameters.choose` garde le premier réglage dont le temps
  estimé tient en 2 secondes : 1 Gio × 4, 1 Gio × 3, 512 Mio × 3, sinon 256 Mio × 3 (plancher).
  Appliqué à la création, au changement de mot de passe et à la récupération. L'outil en ligne
  de commande garde ses options `--ops` et `--mem-mib`.
- **Icône** : dessin original (bouclier blanc et cadenas sur fond bleu), produit par
  `App/Scripts/make-icon.py` (Pillow, outil de développement non embarqué).

## D17 — Touch ID reporté, faute de signature Apple

Pour qu'une clé ne sorte du Trousseau qu'après Touch ID, il faut le trousseau « protégé » de
macOS (contrôle d'accès biométrique), réservé aux apps signées avec un identifiant d'équipe
Apple. Une app signée *ad hoc*, comme celle-ci, reçoit très probablement l'erreur
`errSecMissingEntitlement` (−34018) ; non vérifié ici, la CI ne pouvant pas tester Touch ID.
Une variante qui demande Touch ID puis lit une clé que l'app pourrait lire sans lui a été
écartée : elle donnerait une fausse impression de sécurité. Pour l'activer plus tard : compte
développeur Apple (99 $ par an), certificat « Developer ID » dans les secrets GitHub,
signature et notarisation dans la CI, puis une copie de la clé maître dans le Trousseau, liée
à cet appareil et protégée par `biometryCurrentSet` (jamais le mot de passe). Le compteur
anti-retour en arrière dans le Trousseau attend la même signature : avec une signature ad hoc,
macOS redemanderait l'accès après chaque mise à jour de l'app.
