# Modèle de menace

Document honnête : ce qui est protégé, ce qui ne l'est pas. Mis à jour à chaque étape.
**État actuel : étape 1 (noyau cryptographique seul).** Les protections propres à
l'application (verrouillage automatique, presse-papiers, Quick Look, Touch ID) ne sont
pas encore écrites.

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
| Baisse des paramètres Argon2id dans l'en-tête | Paramètres authentifiés ; bornes maximales contre l'épuisement de la mémoire |

## Ce qui reste visible sans la clé

- Le nombre de fichiers, leur taille approximative et leurs dates de modification.
- La présence d'un coffre et ses paramètres Argon2id.
- L'activité : quand le coffre est modifié.

## Menaces NON couvertes

- **Mac déverrouillé et compromis** : un logiciel malveillant qui tourne avec tes droits peut lire la mémoire de l'app pendant que le coffre est ouvert, voler les fichiers déchiffrés ou intercepter le mot de passe.
- **Enregistreur de frappe** (logiciel ou matériel) : il capture le mot de passe maître.
- **Quelqu'un devant le Mac pendant que le coffre est ouvert.** Le verrouillage automatique (étape 4) réduira cette fenêtre sans la supprimer.
- **Mot de passe faible** : Argon2id ralentit les essais mais ne rend pas sûr un mot de passe devinable.
- **Perte du mot de passe ET de la clé de récupération** : les données sont définitivement perdues. C'est voulu.
- **Mémoire vive** : seuls les tampons de libsodium sont verrouillés en RAM et effacés. Les copies faites par Swift (`String`, `Data`) et par SwiftUI (champ de saisie du mot de passe) ne peuvent pas être effacées de façon fiable et peuvent persister en mémoire, ou dans une image de mise en veille prolongée si le disque n'est pas chiffré. **FileVault est fortement recommandé.**
- **Chaîne d'approvisionnement** : la bibliothèque libsodium précompilée de swift-sodium est utilisée telle quelle (voir DECISIONS.md, D2).
- **Attaques par canaux auxiliaires** sur la machine (mesure du temps, du cache) par un processus local.

## Hypothèses

- macOS et le matériel sont sains au moment de la saisie du mot de passe.
- Le générateur aléatoire du système est fiable (libsodium s'appuie sur lui).
- libsodium 1.0.22 est correctement implémentée.
