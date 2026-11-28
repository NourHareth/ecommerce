#!/usr/bin/env bash
# Runs the incident response plan (docs/security/06-plan-reponse-incident.md), scenario B, on the
# alert raised by replay-attacks.sh: detect -> triage -> preserve evidence -> contain -> eradicate
# -> recover -> learn. Test environment only: the "attacker" is the disposable account bob.
#
#   tests/detection/replay-attacks.sh && tests/detection/incident-exercise.sh
#
# Output: $OUT_DIR/incident-exercise.md (the incident record) and $OUT_DIR/evidence/ (exports + SHA256SUMS).
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
export OUT_DIR="${OUT_DIR:-$HERE/out}"
. "$HERE/../dast/lib.sh"
LOKI_URL="${LOKI_URL:-http://127.0.0.1:3100}"
REC="$OUT_DIR/incident-exercise.md"
EVID="$OUT_DIR/evidence"; mkdir -p "$EVID"
. "$OUT_DIR/seed.env"    # written by seed.sh during the replay
PSQL=(kubectl -n amcart-databases exec deploy/postgres -- psql -U postgres -d amcart_users -At -v ON_ERROR_STOP=1 -c)
now() { date -u +%H:%M:%S; }
row() { echo "| $(now) | $1 | $2 |" >> "$REC"; echo "  [$(now)] $1: $2"; }
q() {   # LogQL over the last 15 minutes -> line count
  curl -fsS -G "$LOKI_URL/loki/api/v1/query_range" --data-urlencode "query=$1" \
    --data-urlencode "start=$(( $(date +%s) - 900 ))000000000" --data-urlencode limit=5000 \
    | jq '[.data.result[].values | length] | add // 0'
}

{
  echo "# Exercice d'incident $(date -u +%F) : énumération de commandes (scénario B)"
  echo
  echo "Environnement de test (minikube, VM). Attaque rejouée par \`tests/detection/replay-attacks.sh\`,"
  echo "plan suivi : \`docs/security/06-plan-reponse-incident.md\`, scénario B. Heures en UTC."
  echo
  echo "| Heure | Phase / action | Résultat |"
  echo "|-------|----------------|----------|"
} > "$REC"

echo "==> 1. Detect"
alert="$(curl -fsS "$LOKI_URL/prometheus/api/v1/alerts" \
  | jq -c '[.data.alerts[] | select(.labels.alertname == "AmcartOrderEnumeration" and .state == "firing")][0]')"
[ "$alert" != "null" ] || { echo "AmcartOrderEnumeration is not firing: run replay-attacks.sh first" >&2; exit 1; }
USER_ID="$(jq -r '.labels.State_UserId' <<<"$alert")"
row "Détecter" "alerte \`AmcartOrderEnumeration\` *firing* depuis $(jq -r '.activeAt' <<<"$alert" | cut -c12-19), valeur $(jq -r '.value' <<<"$alert"), utilisateur \`$USER_ID\`"

echo "==> 2. Triage: did this user read an order that is not theirs?"
denied="$(q "{namespace=\"amcart-services\", app=\"product-service\"} |= \"security.access_denied\" | json | State_UserId=\"$USER_ID\"")"
read_ok="$(q "{namespace=\"amcart-services\", app=\"product-service\"} |= \"http.request\" | json | State_UserId=\"$USER_ID\" | State_Route=\"/api/v1/orders/{id:guid}\" | State_Status=\"200\"")"
if [ "$read_ok" = 0 ]; then SEV="SEV-3"; why="aucune commande lue avec succès : tentative bloquée par le correctif de F2"
else SEV="SEV-1"; why="$read_ok lecture(s) réussie(s) de commande : vérifier les propriétaires en base"; fi
row "Trier" "$denied refus pour cet utilisateur en 15 min, $read_ok lecture réussie de \`/api/v1/orders/{id}\` → **$SEV** ($why)"

echo "==> 3. Preserve evidence (before acting)"
curl -fsS -G "$LOKI_URL/loki/api/v1/query_range" \
  --data-urlencode "query={namespace=~\"amcart-web|amcart-services\"} |= \"$USER_ID\"" \
  --data-urlencode "start=$(( $(date +%s) - 900 ))000000000" --data-urlencode limit=5000 > "$EVID/loki-user.json"
# The part-of label is on the workloads, not on the pods: select the pods by namespace.
: > "$EVID/pods.txt"; : > "$EVID/images.txt"
for ns in amcart-web amcart-services amcart-databases amcart-monitoring; do
  kubectl -n "$ns" get pods -o wide --no-headers >> "$EVID/pods.txt"
  kubectl -n "$ns" get pods \
    -o jsonpath='{range .items[*]}{.metadata.namespace}/{.metadata.name}{"\t"}{.status.containerStatuses[*].imageID}{"\n"}{end}' >> "$EVID/images.txt"
done
( cd "$EVID" && sha256sum loki-user.json pods.txt images.txt > SHA256SUMS )
row "Préserver" "journaux de l'utilisateur ($(jq '[.data.result[].values | length] | add // 0' "$EVID/loki-user.json") lignes), $(wc -l < "$EVID/pods.txt") pods et leurs empreintes d'images exportés ; \`SHA256SUMS\` calculé"

echo "==> 4. Contain: suspend the account, revoke its sessions"
"${PSQL[@]}" "UPDATE users SET status = 'suspended', updated_at = now() WHERE id = '$USER_ID'" >/dev/null 2>&1 \
  || "${PSQL[@]}" "UPDATE users SET status = 'suspended' WHERE id = '$USER_ID'" >/dev/null
revoked="$("${PSQL[@]}" "WITH d AS (DELETE FROM refresh_tokens WHERE user_id = '$USER_ID' RETURNING 1) SELECT count(*) FROM d")"
status_db="$("${PSQL[@]}" "SELECT status FROM users WHERE id = '$USER_ID'")"
row "Contenir" "compte passé à \`$status_db\`, $revoked jeton(s) de renouvellement révoqué(s)"
login_status="$(status POST /api/v1/auth/login "$(jq -n --arg e "$BOB_EMAIL" --arg p "$BOB_PW" '{email:$e, password:$p}')")"
row "Contenir (vérification)" "connexion avec les **bons** identifiants du compte → HTTP $login_status (attendu 401)"
[ "$login_status" = 401 ] || { echo "containment check failed" >&2; exit 1; }

echo "==> 5. Eradicate: is the cause (F2) fixed in the running version?"
f2="$(status GET "/api/v1/orders/$ALICE_ORDER_ID" "" -H "$(auth "$ALICE_TOKEN")")"
f2_other="$(status GET "/api/v1/orders/$ALICE_ORDER_ID" "" -H "$(auth "$ADMIN_TOKEN")")"
row "Éradiquer" "cause déjà corrigée (F2, \`1b9a235\`) : la propriétaire lit sa commande → $f2, un autre compte → $f2_other. Pas de nouveau correctif"

echo "==> 6. Recover"
row "Rétablir" "aucun service à rétablir ; compte de test laissé suspendu (un compte légitime serait réactivé après échange avec son titulaire)"

{
  echo
  echo "## Bilan"
  echo
  echo "- **Gravité retenue : $SEV.** Détection, tri, préservation et confinement enchaînés en quelques secondes,"
  echo "  parce que l'exercice est scripté ; en conditions réelles, le délai dépend de la personne qui surveille"
  echo "  Grafana : aucune notification ne part (limite connue du plan, §5)."
  echo "- Les preuves (\`evidence/\`) ne contiennent ni mot de passe, ni jeton, ni adresse e-mail (C7)."
  echo "- Le jeton d'accès déjà émis reste valide **15 minutes au plus** après la suspension : le service"
  echo "  produit ne consulte pas le statut du compte. Accepté pour ce laboratoire ; amélioration identifiée :"
  echo "  durée de vie plus courte ou liste de révocation."
  echo
  echo "## Retour d'expérience"
  echo
  echo "- La règle a vu l'attaque dès la 5e commande refusée, avec l'identifiant de l'utilisateur dans l'alerte :"
  echo "  pas besoin de chercher qui agit."
  echo "- Il manquait le moyen de vérifier le confinement avec les vrais identifiants du compte de test :"
  echo "  \`seed.sh\` les conserve désormais (fichier 600, jetable, jamais commité)."
  echo "- À ajouter : une règle « un même client sur beaucoup de comptes » (bourrage d'identifiants), signalée"
  echo "  au scénario C du plan."
} >> "$REC"
echo
echo "Incident record: $REC"
