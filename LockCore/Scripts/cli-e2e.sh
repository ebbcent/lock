#!/usr/bin/env bash
# Tests de bout en bout de l'outil `lock`.
# Données uniquement fictives, dans un dossier temporaire supprimé à la fin.
# Utilisation : Scripts/cli-e2e.sh <chemin de l'exécutable lock>
set -euo pipefail

BIN="$1"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
V="$WORK/Test.vault"
PW="mot-de-passe-fictif-e2e"
FAST=(--ops 1 --mem-mib 8)   # paramètres faibles, réservés aux tests

fail() { echo "ÉCHEC : $*" >&2; exit 1; }
step() { echo "== $*"; }
# Inverse un bit d'un octet d'un fichier, à la position donnée.
flip_byte() { perl -e 'open(F,"+<",$ARGV[0]) or die; binmode F; seek F,$ARGV[1],0; read F,$c,1; seek F,$ARGV[1],0; print F chr(ord($c)^1); close F' "$1" "$2"; }

step "aide et erreurs d'usage"
"$BIN" help | grep -q "lock create" || fail "aide"
set +e
"$BIN" list "$V" --option-inconnue >/dev/null 2>&1; [ $? -eq 2 ] || fail "option inconnue non refusée"
"$BIN" commande-inconnue >/dev/null 2>&1; [ $? -eq 2 ] || fail "commande inconnue non refusée"
printf 'court\n' | "$BIN" create "$V" "${FAST[@]}" --password-stdin >/dev/null 2>&1; [ $? -eq 1 ] || fail "mot de passe trop court accepté"
set -e
[ ! -e "$V" ] || fail "coffre créé malgré l'erreur"

step "create"
OUT=$(printf '%s\n' "$PW" | "$BIN" create "$V" "${FAST[@]}" --password-stdin)
RK=$(printf '%s\n' "$OUT" | sed -n 's/.*Clé de récupération : \([A-Z2-7-]*\).*/\1/p')
[ -n "$RK" ] || fail "clé de récupération non affichée"
[ -f "$V/.metadata_never_index" ] || fail "marqueur Spotlight absent"
set +e
printf '%s\n' "$PW" | "$BIN" create "$V" "${FAST[@]}" --password-stdin >/dev/null 2>&1; [ $? -eq 1 ] || fail "coffre existant écrasé"
set -e

step "add, add-secret, add-note"
head -c 300000 /dev/urandom > "$WORK/document-fictif.bin"
printf '%s\n' "$PW" | "$BIN" add "$V" "$WORK/document-fictif.bin" --name "Doc fictif" --tag papiers --password-stdin 2>/dev/null
printf '%s\nSECRET_FICTIF=123\n' "$PW" | "$BIN" add-secret "$V" --name "Secret fictif" --tag api --password-stdin
printf '%s\nLigne 1 de la note fictive\nLigne 2 é à ç\n' "$PW" | "$BIN" add-note "$V" --name "Note fictive" --password-stdin

step "list"
LIST=$(printf '%s\n' "$PW" | "$BIN" list "$V" --password-stdin)
echo "$LIST"
for name in "Doc fictif" "Secret fictif" "Note fictive"; do
  echo "$LIST" | grep -q "$name" || fail "$name absent de la liste"
done
SECRETS=$(printf '%s\n' "$PW" | "$BIN" list "$V" --kind secret --password-stdin)
echo "$SECRETS" | grep -q "Secret fictif" || fail "filtre --kind"
! echo "$SECRETS" | grep -q "Doc fictif" || fail "filtre --kind laisse passer un document"

step "extract"
printf '%s\n' "$PW" | "$BIN" extract "$V" "Doc fictif" --out "$WORK/sortie.bin" --password-stdin 2>/dev/null
cmp "$WORK/document-fictif.bin" "$WORK/sortie.bin" || fail "document extrait différent"
[ "$(stat -f %Lp "$WORK/sortie.bin")" = "600" ] || fail "permissions du fichier extrait"
SECRET=$(printf '%s\n' "$PW" | "$BIN" extract "$V" "Secret fictif" --password-stdin)
[ "$SECRET" = "SECRET_FICTIF=123" ] || fail "secret extrait différent"
NOTE=$(printf '%s\n' "$PW" | "$BIN" extract "$V" "Note fictive" --out - --password-stdin)
[ "$NOTE" = "$(printf 'Ligne 1 de la note fictive\nLigne 2 é à ç')" ] || fail "note extraite différente"
set +e
printf '%s\n' "$PW" | "$BIN" extract "$V" "Doc fictif" --out "$WORK/sortie.bin" --password-stdin >/dev/null 2>&1
[ $? -eq 1 ] || fail "fichier de sortie existant écrasé"
set -e

step "rien de lisible dans le coffre"
for needle in "SECRET_FICTIF" "Doc fictif" "Note fictive" "papiers" "Ligne 1"; do
  ! grep -rqa "$needle" "$V" || fail "« $needle » lisible en clair dans le coffre"
done

step "mauvais mot de passe"
set +e
printf 'mauvais-mot-de-passe\n' | "$BIN" list "$V" --password-stdin >/dev/null 2>&1; [ $? -eq 1 ] || fail "mauvais mot de passe accepté"
set -e

step "check"
printf '%s\n' "$PW" | "$BIN" check "$V" --password-stdin | grep -q "Coffre intact" || fail "check sur coffre sain"

step "altération détectée"
DOC_ID=$(echo "$LIST" | grep "Doc fictif" | awk '{print $1}')
OBJECT=$(ls "$V/objects/" | grep "^$DOC_ID")
flip_byte "$V/objects/$OBJECT" 70000
set +e
REPORT=$(printf '%s\n' "$PW" | "$BIN" check "$V" --password-stdin 2>/dev/null); CODE=$?
set -e
echo "$REPORT"
[ $CODE -eq 1 ] || fail "check n'a pas signalé l'altération"
echo "$REPORT" | grep -q "ALTÉRÉ" || fail "élément altéré non nommé"
set +e
printf '%s\n' "$PW" | "$BIN" extract "$V" "Doc fictif" --out "$WORK/altere.bin" --password-stdin >/dev/null 2>&1; CODE=$?
set -e
[ $CODE -eq 1 ] || fail "élément altéré extrait"
[ ! -e "$WORK/altere.bin" ] || fail "sortie partielle laissée sur le disque"

step "remove"
set +e
printf '%s\n' "$PW" | "$BIN" remove "$V" "Doc fictif" --password-stdin >/dev/null 2>&1; [ $? -eq 1 ] || fail "suppression sans confirmation"
set -e
printf '%s\n' "$PW" | "$BIN" remove "$V" "Doc fictif" --yes --password-stdin
[ -z "$(ls "$V/objects/" | grep "^$DOC_ID" || true)" ] || fail "fichier chiffré non supprimé"
printf '%s\n' "$PW" | "$BIN" check "$V" --password-stdin | grep -q "Coffre intact" || fail "check après suppression"

step "passwd"
PW2="deuxieme-mot-de-passe-fictif"
printf '%s\n%s\n' "$PW" "$PW2" | "$BIN" passwd "$V" "${FAST[@]}" --password-stdin 2>/dev/null
set +e
printf '%s\n' "$PW" | "$BIN" list "$V" --password-stdin >/dev/null 2>&1; [ $? -eq 1 ] || fail "ancien mot de passe encore accepté"
set -e
printf '%s\n' "$PW2" | "$BIN" list "$V" --password-stdin | grep -q "Secret fictif" || fail "nouveau mot de passe"

step "recover"
PW3="troisieme-mot-de-passe-fictif"
set +e
printf 'AAAAA-BBBBB\n%s\n' "$PW3" | "$BIN" recover "$V" "${FAST[@]}" --password-stdin >/dev/null 2>&1; [ $? -eq 1 ] || fail "clé de récupération invalide acceptée"
set -e
printf '%s\n%s\n' "$RK" "$PW3" | "$BIN" recover "$V" "${FAST[@]}" --password-stdin 2>/dev/null
printf '%s\n' "$PW3" | "$BIN" list "$V" --password-stdin | grep -q "Secret fictif" || fail "mot de passe après récupération"

step "backup et restore"
B="$WORK/sauvegarde.lockbackup"
R="$WORK/Restaure.vault"
printf '%s\n' "$PW3" | "$BIN" backup "$V" --out "$B" --password-stdin
[ "$(stat -f %Lp "$B")" = "600" ] || fail "permissions de la sauvegarde"
grep -q "SECRET_FICTIF" "$B" && fail "secret en clair dans la sauvegarde"
set +e
printf '%s\n' "$PW3" | "$BIN" backup "$V" --out "$B" --password-stdin >/dev/null 2>&1; [ $? -eq 1 ] || fail "sauvegarde existante écrasée"
printf 'mauvais-mot-de-passe\n' | "$BIN" restore "$B" "$R" --password-stdin >/dev/null 2>&1; [ $? -eq 1 ] || fail "mauvais mot de passe accepté"
set -e
[ ! -e "$R" ] || fail "dossier partiel laissé après un refus"
printf '%s\n' "$PW3" | "$BIN" restore "$B" "$R" --password-stdin
printf '%s\n' "$PW3" | "$BIN" extract "$R" "Secret fictif" --out - --password-stdin 2>/dev/null | grep -q "SECRET_FICTIF=123" || fail "contenu restauré différent"
printf '%s\n' "$PW3" | "$BIN" check "$R" --password-stdin | grep -q "Coffre intact" || fail "check du coffre restauré"
rm -rf "$R"
cp "$B" "$WORK/alteree.lockbackup"
flip_byte "$WORK/alteree.lockbackup" $(( $(stat -f %z "$B") / 2 ))
set +e
printf '%s\n' "$PW3" | "$BIN" restore "$WORK/alteree.lockbackup" "$R" --password-stdin >/dev/null 2>&1; [ $? -eq 1 ] || fail "sauvegarde altérée acceptée"
set -e
[ ! -e "$R" ] || fail "dossier partiel laissé après une altération"

step "new-recovery-key"
OUT=$(printf '%s\n' "$PW3" | "$BIN" new-recovery-key "$V" --password-stdin)
RK2=$(printf '%s\n' "$OUT" | sed -n 's/.*Clé de récupération : \([A-Z2-7-]*\).*/\1/p')
[ -n "$RK2" ] && [ "$RK2" != "$RK" ] || fail "nouvelle clé de récupération"
set +e
printf '%s\n%s\n' "$RK" "$PW3" | "$BIN" recover "$V" "${FAST[@]}" --password-stdin >/dev/null 2>&1; [ $? -eq 1 ] || fail "ancienne clé de récupération encore acceptée"
set -e
printf '%s\n' "$RK2" | "$BIN" restore "$B" "$R" --recovery --password-stdin >/dev/null 2>&1 && fail "la sauvegarde ancienne ne doit pas s'ouvrir avec la nouvelle clé" || true
rm -rf "$R"
printf '%s\n' "$RK" | "$BIN" restore "$B" "$R" --recovery --password-stdin
printf '%s\n%s\n' "$RK2" "$PW3" | "$BIN" recover "$V" "${FAST[@]}" --password-stdin 2>/dev/null

step "benchmark"
"$BIN" benchmark

echo "Tous les tests de bout en bout sont passés."
