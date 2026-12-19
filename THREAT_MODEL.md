# Modèle de menace

Document honnête : ce qui est protégé, ce qui ne l'est pas. Mis à jour à chaque étape.
**État actuel : étape 4 (noyau, outil en ligne de commande, application), sans Touch ID.**

## Ce que l'on protège

Le contenu des documents, des secrets et des notes, ainsi que leurs métadonnées (noms, tags,
types), contre quelqu'un qui obtient **les fichiers du coffre sans le mot de passe ni la clé
de récupération**.

## Menaces couvertes (par conception)

| Scénario | Protection |
|---|---|
| Vol du Mac éteint ou du disque | Fichiers chiffrés (XChaCha20-Poly1305) ; clé dérivée par Argon2id, coûteuse à attaquer par force brute |
| Copie du dossier du coffre (clé USB, sauvegarde, Time Machine, cloud tiers) | Idem : seuls des fichiers chiffrés et un en-tête sans secret sont copiés |
| Modification d'un fichier, d'un bloc ou de l'en-tête | Chiffrement authentifié : refus avec un message clair |
| Troncature, permutation de blocs, ajout en fin de fichier | Étiquette FINAL et compteur interne de `secretstream` |
| Substitution d'un fichier chiffré par un autre | Identifiants du coffre et du fichier dans les données associées |
| Index d'un autre coffre, ou index altéré | Index authentifié et lié à l'identifiant du coffre |
| Spotlight | Marqueur `.metadata_never_index`, et rien de lisible à indexer de toute façon |
| Baisse des paramètres Argon2id dans l'en-tête | Paramètres authentifiés ; bornes maximales contre l'épuisement de la mémoire |
| Copie ou vol d'une sauvegarde `.lockbackup` | Même protection que le coffre : contenu déjà chiffré, emballé dans un second flux authentifié |
| Sauvegarde altérée, tronquée, prolongée, ou en-tête échangé | Flux authentifié avec l'en-tête dans les données associées : restauration refusée, aucun dossier partiel laissé |
| Sauvegarde forgée pour écrire hors du dossier restauré | Seuls `index.enc` et `objects/<64 hex>.enc` sont acceptés ; chaque fichier est créé sans écraser |
| Coffre laissé ouvert | Verrouillage automatique : inactivité, mise en veille, verrouillage de session, économiseur d'écran, changement d'utilisateur |
| Clé de récupération exposée (vue, photographiée) | *Nouvelle clé de récupération* : l'ancienne ne déverrouille plus le coffre |

## Ce qui reste visible sans la clé

- Le nombre de fichiers, leur taille approximative et leurs dates de modification.
- La présence d'un coffre et ses paramètres Argon2id.
- L'activité : quand le coffre est modifié.

## Menaces NON couvertes

- **Retour en arrière** : quelqu'un qui peut écrire dans le dossier peut remettre une *ancienne* version, intacte, de l'index ou d'un élément (par exemple depuis une sauvegarde), et ainsi faire réapparaître un élément supprimé ou une ancienne version. C'est indétectable sans état de référence hors du coffre. Un compteur gardé dans le Trousseau le permettrait ; il est reporté tant que l'app n'a pas de vraie signature Apple (DECISIONS.md, D17).
- **Fichier d'origine** : `lock add` ne supprime pas le fichier ajouté, qui reste en clair sur le disque. Sur un SSD avec APFS, l'effacement sûr d'un fichier n'est pas garanti.
- **Fichiers extraits** : `lock extract --out` écrit en clair sur le disque (permissions 0600), à ta demande explicite. Il faut les supprimer après usage. La sortie standard évite d'écrire un fichier.
- **Historique du shell** : les chemins et les noms tapés dans une commande (`lock add ~/passeport.pdf --name …`) restent dans l'historique du terminal. Les secrets eux-mêmes passent par une saisie masquée (`add-secret`).
- **Mac déverrouillé et compromis** : un logiciel malveillant qui tourne avec tes droits peut lire la mémoire de l'app pendant que le coffre est ouvert, voler les fichiers déchiffrés ou intercepter le mot de passe.
- **Enregistreur de frappe** (logiciel ou matériel) : il capture le mot de passe maître.
- **Quelqu'un devant le Mac pendant que le coffre est ouvert.** Le verrouillage automatique réduit cette fenêtre sans la supprimer : pendant le délai d'inactivité choisi (5 minutes par défaut), le coffre reste ouvert. Verrouille avec ⌘L en partant.
- **Signal de verrouillage de session** : il repose sur une notification système non documentée (`com.apple.screenIsLocked`). Si une version future de macOS la supprime, le verrouillage à la mise en veille, au changement d'utilisateur et après inactivité resterait en place.
- **Anciennes sauvegardes** : une sauvegarde garde l'en-tête de son époque. Après un changement de mot de passe ou une nouvelle clé de récupération, une ancienne sauvegarde s'ouvre toujours avec l'**ancien** mot de passe ou l'**ancienne** clé. Si l'un d'eux a fuité, supprime les anciennes sauvegardes et refais-en une. Restaurer une ancienne sauvegarde est aussi, par nature, un retour en arrière.
- **Touch ID** : non disponible (pas de signature Apple, voir DECISIONS.md, D17). Le mot de passe reste le seul moyen de déverrouiller, avec la clé de récupération.
- **Mot de passe faible** : Argon2id ralentit les essais mais ne rend pas sûr un mot de passe devinable.
- **Perte du mot de passe ET de la clé de récupération** : les données sont définitivement perdues. C'est voulu.
- **Mémoire vive** : seuls les tampons de libsodium sont verrouillés en RAM et effacés. Les copies faites par Swift (`String`, `Data`) et par SwiftUI (champ de saisie du mot de passe) ne peuvent pas être effacées de façon fiable et peuvent persister en mémoire, ou dans une image de mise en veille prolongée si le disque n'est pas chiffré. **FileVault est fortement recommandé.**
- **Application (étape 3)** :
  - *Mots de passe et textes dans l'interface* : SwiftUI garde le contenu des champs (mot de passe, secret révélé, note en cours d'édition) dans des `String` qui ne peuvent pas être effacées. Ils sont vidés dès que possible, sans garantie.
  - *Capture d'écran et partage d'écran* : les fenêtres demandent à être exclues des captures (`sharingType = .none`), mais les versions récentes de macOS peuvent ignorer cette demande pour les outils de capture du système. Ne compte pas dessus.
  - *Impression de la clé de récupération* : le travail d'impression passe par le système et peut rester dans la file d'impression ou dans un PDF si tu choisis « Enregistrer au format PDF ». Préfère la recopier à la main.
  - *Export d'un élément* : le fichier exporté est en clair, à l'endroit choisi. À supprimer après usage.
  - *Glisser-déposer et ajout* : le fichier d'origine reste en clair où il était.
  - *Signature ad hoc* : sans signature d'un développeur identifié, macOS ne peut pas garantir que l'app téléchargée est bien celle compilée par GitHub. Vérifie l'exécution d'origine dans l'onglet *Actions*.
- **Chaîne d'approvisionnement** : la bibliothèque libsodium précompilée de swift-sodium est utilisée telle quelle (voir DECISIONS.md, D2).
- **Attaques par canaux auxiliaires** sur la machine (mesure du temps, du cache) par un processus local.

## Hypothèses

- macOS et le matériel sont sains au moment de la saisie du mot de passe.
- Le générateur aléatoire du système est fiable (libsodium s'appuie sur lui).
- libsodium 1.0.22 est correctement implémentée.
