# Tests et démonstration, pas à pas

Ce guide permet de vérifier **chaque critère d'acceptation** du cahier des charges (§9) sur le
déploiement de test, puis de dérouler la démonstration live (§5 : « pipeline qui bloque, application
durcie, une détection »). Chaque test donne la commande, le résultat attendu et la preuve déjà
enregistrée, à montrer si le direct échoue.

Tous les tests offensifs visent **uniquement** notre propre instance (cahier §6).

---

## 0. Préparer l'environnement (à faire avant, compter 10 minutes)

Sur la VM (`ssh <utilisateur>@<IP-VM>`), dans le clone `~/amcart` :

```bash
minikube -p amcart start                       # le cluster existe déjà : redémarrage simple
cd ~/amcart && git switch main && git pull
kubectl get pods -A | grep amcart              # tout doit être Running (web, services, databases, monitoring)
kubectl -n argocd get applications.argoproj.io amcart   # attendu : Synced  Healthy
```

L'application n'est plus déployée à la main : Argo CD applique la dernière version livrée par la CI,
en une minute environ après la fusion. `deploy/scripts/deploy.sh` ne fait plus que recréer les secrets.
Si la supervision a changé : `deploy/scripts/deploy-monitoring.sh`.

Le réseau de la VM est lent : **ne jamais télécharger d'image pendant la démonstration**. Toutes les
images (application, Kyverno, Loki, Alloy, Grafana, cosign) doivent être déjà présentes. Donc **aucune
fusion sur `main` le jour J** : chaque fusion livre de nouvelles images.

Exposer les interfaces **sur la VM uniquement** (127.0.0.1), puis y accéder depuis le poste par un
tunnel SSH :

```bash
# sur la VM
kubectl -n amcart-web port-forward svc/ui 8080:8080 &
kubectl -n amcart-monitoring port-forward svc/grafana 3000:3000 &
kubectl -n argocd port-forward svc/argocd-server 8443:443 &
```
```powershell
# sur le poste Windows (laisser la fenêtre ouverte)
ssh -N -L 127.0.0.1:18080:127.0.0.1:8080 -L 127.0.0.1:13000:127.0.0.1:3000 -L 127.0.0.1:18443:127.0.0.1:8443 <utilisateur>@<IP-VM>
```

- Boutique : <http://localhost:18080>
- Grafana : <http://localhost:13000>, utilisateur `admin`, mot de passe dans `~/.config/amcart/secrets.env`
  sur la VM (`grep GRAFANA ~/.config/amcart/secrets.env`).
- Argo CD : <https://localhost:18443>, utilisateur `admin`. Le certificat est autosigné : le navigateur
  affiche un avertissement, c'est attendu en laboratoire. Pour le mot de passe, voir `deploy/README.md` §7.

Si la VM redémarre, les `port-forward` meurent : les relancer. Après un redéploiement, un
`port-forward` vers un pod remplacé meurt aussi.

---

## 1. Tests de régression de sécurité (unitaires)

**Ce que ça prouve :** chaque correctif (F1, F2, F3, C5, C7) et la télémétrie ont un test qui échouait
avant le correctif et passe après.

```bash
# sur la VM, dans une copie jetable (le SDK écrit en root dans bin/ et obj/)
rm -rf /tmp/amcart-src && cp -r ~/amcart/src /tmp/amcart-src
docker run --rm -v /tmp/amcart-src:/src -w /src mcr.microsoft.com/dotnet/sdk:8.0 \
  dotnet test AmCart.sln -c Release --filter "FullyQualifiedName~Security|FullyQualifiedName~Observability"
docker run --rm -v /tmp:/t alpine rm -rf /t/amcart-src
```

**Attendu :** tous les tests passent. La suite complète (≈ 93 tests) tourne à chaque PR dans le job
*Build & test (.NET)*.
**Preuve « avant / après » :** `docs/evidence/2026-11-25-tests-regression-F1-F3.txt` (7 échecs avant les
correctifs, 9/9 après).

---

## 2. L'application tourne, conteneurisée et durcie, sur l'orchestrateur

```bash
kubectl get pods -A | grep amcart
kubectl -n amcart-services get deploy user-service -o jsonpath='{.spec.template.spec.securityContext}{"\n"}{.spec.template.spec.containers[0].securityContext}{"\n"}'
kubectl -n amcart-services get pods -o jsonpath='{range .items[*]}{.metadata.name}{"  "}{.spec.containers[0].image}{"\n"}{end}'
```

**Attendu :**
- tous les pods sont `Running` ;
- `runAsNonRoot: true`, `readOnlyRootFilesystem: true`, `capabilities.drop: [ALL]`,
  `allowPrivilegeEscalation: false`, seccomp `RuntimeDefault` ;
- les images sont `ghcr.io/nourhareth/amcart-…@sha256:…` : référencées par **digest**, jamais par
  `:latest` ni par une étiquette modifiable (voir §9).

Côté image, chaque PR exécute le job *Image* : scan Trivy (CVE et secrets), refus d'une image qui
tourne en root, démarrage réel en lecture seule et sans capacité.

---

## 3. Un secret poussé ou une vulnérabilité critique fait échouer le pipeline

**Preuve enregistrée :** la première exécution du pipeline sur la base vulnérable est rouge **pour les
bonnes raisons**, contrôle par contrôle :
[CI #45490691771](https://github.com/NourHareth/ecommerce/actions/runs/45490691771).

| Faille | Contrôle en échec |
|--------|-------------------|
| F1 | SAST, règle `efcore-raw-sql-non-constant` |
| F4 | Dependencies, CVE-2023-46233 CRITICAL |
| F5 | Secrets, plus les images .NET |
| F6 | IaC, plus Image ui |

**En direct, en quelques secondes, sans rien pousser** (sur la VM) :

```bash
# a) un secret : Gitleaks le trouve et le CAVIARDE dans sa sortie
#    La valeur est générée à l'exécution : ce guide ne contient donc aucun « secret » que Gitleaks
#    pourrait trouver dans le dépôt (une première version en contenait un, purgé avec F5).
mkdir -p /tmp/demo-secret
printf '{ "Jwt": { "Secret": "%s" } }\n' "demo-$(openssl rand -hex 16)" > /tmp/demo-secret/appsettings.json
docker run --rm -v /tmp/demo-secret:/scan -v ~/amcart/.gitleaks.toml:/cfg.toml:ro \
  zricethezav/gitleaks:v8.30.1 dir /scan --config /cfg.toml --redact; echo "exit=$?"   # attendu : leaks found, exit=1

# b) une dépendance critique : Trivy casse avec le même seuil que la CI
mkdir -p /tmp/demo-vuln && cat > /tmp/demo-vuln/package-lock.json <<'EOF'
{"name":"demo","lockfileVersion":3,"requires":true,
 "packages":{"":{"dependencies":{"crypto-js":"4.1.1"}},"node_modules/crypto-js":{"version":"4.1.1"}}}
EOF
trivy fs --skip-db-update --scanners vuln --severity HIGH,CRITICAL --ignore-unfixed --exit-code 1 /tmp/demo-vuln; echo "exit=$?"
```

**Avec une vraie PR** (à préparer la veille, la CI prend quelques minutes) :
1. Créer une branche `demo/pipeline-bloque`.
2. Dans `src/Frontends/ui-app/Dockerfile`, remplacer `USER 101` par `USER root` : c'est le retour de F6.
3. Pousser et ouvrir la PR.

**Attendu :** les jobs *Image ui* (« runs as root ») et *IaC* sont rouges. Ce sont des contrôles
**requis**, donc GitHub **refuse la fusion**. Ne jamais fusionner cette PR : la fermer après la
démonstration.

Ne jamais pousser un faux secret dans une branche : Gitleaks parcourt **tout** l'historique, la branche
de démonstration rendrait le contrôle rouge pour tout le monde.

---

## 4. Aucun secret dans l'historique

```bash
git clone https://github.com/NourHareth/ecommerce.git /tmp/check && cd /tmp/check
docker run --rm -v "$PWD:/repo" zricethezav/gitleaks:v8.30.1 git /repo --config /repo/.gitleaks.toml --redact
```

**Attendu : `no leaks found`.** Le job *Secrets* (Gitleaks sur tout l'historique) est vert depuis la
purge F5 du 2026-11-28 ([CI #46181859796](https://github.com/NourHareth/ecommerce/actions/runs/46181859796)).
L'ordre « révoquer d'abord, purger ensuite » est tracé ici :
- rotation : `docs/evidence/2026-11-25-rotation-secrets.txt` ;
- purge : `docs/evidence/2026-11-28-purge-historique.md`.

---

## 5. Une charge non conforme est refusée par l'admission

```bash
cd ~/amcart && deploy/scripts/verify-hardening.sh
```

**Attendu : `Result: 14 passed, 0 failed`.**

| Partie | Ce qui est vérifié |
|--------|--------------------|
| A, admission | pod root et privilégié refusé par Pod Security ; pod conforme à PSA mais avec `:latest`, sans limites et en écriture refusé par **Kyverno** ; Deployment non durci refusé ; pod durci **accepté** (témoin) |
| B, réseau | les flux nécessaires passent ; `ui → postgres`, `ui → Internet`, `postgres → services` et `postgres → Internet` sont bloqués |
| C, application | la boutique répond de bout en bout après la segmentation |

En direct, l'essai le plus parlant :

```bash
kubectl -n amcart-web run intrus --image=nginx:latest --restart=Never
# attendu : Error ... violates PodSecurity "restricted:latest" ... (refusé, rien n'est créé)
```

**Preuve :** `docs/evidence/2026-11-24-verify-hardening.txt`. Le même résultat, 14/14, a été obtenu
le 2026-11-28 avec la pile d'observabilité.

---

## 6. Le scan dynamique authentifié confirme, puis ne trouve plus, les failles corrigées

Le job *DAST* de chaque PR :
1. déploie le build dans un cluster kind **jetable** ;
2. crée des comptes aux mots de passe aléatoires ;
3. lance les tests de logique métier et ZAP authentifié.

| | Avant correctifs ([CI #45502066755](https://github.com/NourHareth/ecommerce/actions/runs/45502066755)) | Après ([CI #45510111502](https://github.com/NourHareth/ecommerce/actions/runs/45510111502)) |
|--|--|--|
| F1 : erreur SQL sur `quick-search [q]` | confirmée par ZAP, avec preuve | absente |
| F2 : Bob lit la commande d'Alice | **200** | **404** |
| F3 : prix payé pour un article à 49,99 | **0,01** | **49,99** |

Rapports téléchargeables dans l'artefact `dast-reports` de chaque exécution.
**Preuves :** `docs/evidence/2026-11-24-dast-avant-correctifs.md`, `docs/evidence/2026-11-25-dast-apres-correctifs.md`.

Les tests de logique métier se rejouent aussi sur la VM :

```bash
cd ~/amcart && export BASE_URL=http://127.0.0.1:8080
tests/dast/seed.sh && tests/dast/business-logic.sh      # attendu : F2 → 404, F3 → 49.99
```

---

## 7. Une attaque apparaît dans la télémétrie et déclenche le plan de réponse

```bash
cd ~/amcart
tests/detection/replay-attacks.sh       # rejoue 3 attaques et vérifie toute la chaîne
tests/detection/incident-exercise.sh    # déroule le plan de réponse (scénario B) sur l'alerte obtenue
```

**Attendu du rejeu : `ALL CHECKS PASSED`.** Il vérifie que :
- le **même identifiant de corrélation** apparaît dans le journal de la passerelle et dans celui du
  service ;
- les événements `injection_attempt` (3), `access_denied` et `auth_failed` (12) sont enregistrés ;
- **aucune charge, aucune adresse e-mail, aucun jeton** n'apparaît dans les journaux ;
- les alertes `AmcartInjectionAttempt`, `AmcartOrderEnumeration` et `AmcartLoginBruteForce` passent
  à *firing*, en une quinzaine de secondes.

**Attendu de l'exercice :** une fiche d'incident complète, écrite dans `tests/detection/out/incident-exercise.md`, avec :
- la détection, puis le tri (SEV-3, puisque aucune commande d'autrui n'a été lue) ;
- les preuves exportées avec leur empreinte SHA-256 ;
- le compte suspendu et ses sessions révoquées ;
- la connexion avec les **bons** identifiants refusée (401).

Dans Grafana :
- *Alerting → Alert rules* : les trois règles passent au rouge ;
- *Dashboards → AmCart · Sécurité* : compteurs, événements récents ;
- panneau « Suivre une requête » : coller un correlation ID affiché par le rejeu, et la ligne nginx
  apparaît avec les lignes des services.

**Preuve :** `docs/evidence/2026-11-28-detection-et-incident.md`.
Les alertes retombent 5 minutes après la dernière attaque : attendre ce délai avant de rejouer, pour
que la transition soit visible.

---

## 8. Le rapport corrige et trace chaque faille, et assume ses limites

| Document | Ce qu'il montre |
|----------|-----------------|
| `docs/security/01-registre-des-failles.md` | pour chaque faille : documentée, démontrée, corrigée, vérifiée, avec le commit et l'exécution de CI |
| `docs/security/03-politique-de-blocage.md` §5 | ce que le pipeline **ne prouve pas** |
| `docs/rapport/` | le rapport, avec sa réflexion critique |

---

## 9. Livraison continue : ce qui tourne est ce qui a été scanné et signé

**Ce que ça prouve :**
- une fusion sur `main` est livrée sans intervention, et seulement si la `Security gate` est verte ;
- le cluster exécute **exactement** l'image scannée, et elle est signée par la CI de `main` ;
- une modification manuelle du cluster est annulée.

```bash
# 1. Argo CD suit la branche deploy/vm, écrite par la CI
kubectl -n argocd get applications.argoproj.io amcart \
  -o jsonpath='{.status.sync.status} {.status.health.status} {.status.sync.revision}{"\n"}'
# attendu : Synced Healthy <commit « deploy(vm): … » de la branche deploy/vm>

# 2. Le digest qui tourne = le digest écrit par la CI
git -C ~/amcart fetch -q origin deploy/vm
git -C ~/amcart show origin/deploy/vm:deploy/k8s/overlays/vm/kustomization.yaml | grep digest
for ns in amcart-services amcart-web; do
  kubectl -n "$ns" get pods -o jsonpath='{range .items[*]}{.status.containerStatuses[0].imageID}{"\n"}{end}'
done
# attendu : les mêmes trois sha256

# 3. La signature (image cosign à télécharger LA VEILLE, version et empreinte de la CI)
COSIGN=ghcr.io/sigstore/cosign/cosign:v3.1.4@sha256:0f06154836d2de34f887a5c273506d52ca43edaa1d9e53e6510fa78a48f69c2d
IMG=$(kubectl -n amcart-web get pod -l app=ui -o jsonpath='{.items[0].status.containerStatuses[0].imageID}')
docker run --rm "$COSIGN" verify "$IMG" \
  --certificate-identity https://github.com/NourHareth/ecommerce/.github/workflows/ci.yml@refs/heads/main \
  --certificate-oidc-issuer https://token.actions.githubusercontent.com > /dev/null && echo "signature OK"

# 4. selfHeal : Git dit 1 réplique, on en demande 3 à la main
kubectl -n amcart-web scale deploy/ui --replicas=3; sleep 5
kubectl -n amcart-web get deploy ui -o jsonpath='{.spec.replicas}{"\n"}'   # attendu : 1
```

Dans l'interface d'Argo CD, l'application `amcart` affiche :
- l'arbre des ressources ;
- le commit `deploy(vm): …` en cours ;
- l'historique des synchronisations, où la correction du `scale` apparaît.

**Retour arrière :** faire un `git revert` du dernier commit `deploy(vm): …` sur `deploy/vm`. Argo CD
réapplique la version précédente.

**Preuve :** `docs/evidence/2026-11-29-premiere-livraison-gitops.md`, avec :
- [CI #46252862160](https://github.com/NourHareth/ecommerce/actions/runs/46252862160), qui contient le
  `cosign verify` des trois images ;
- les digests, identiques de la CI au pod ;
- `verify-hardening` à 14/14 sur les pods livrés ;
- `selfHeal` en 2 s ;
- les cinq problèmes que seule la première livraison réelle a révélés.

---

## Démonstration live (8 à 10 minutes)

| Temps | Partie | Action | Ce qu'on montre |
|-------|--------|--------|-----------------|
| 0:00 | Pipeline qui bloque | PR `demo/pipeline-bloque` ouverte sur GitHub, puis l'exécution #45490691771 | contrôles rouges, bouton de fusion bloqué ; le pipeline a attrapé F1, F4, F5 et F6 |
| 2:00 | Pipeline qui bloque (direct) | §3 a) Gitleaks sur un faux secret | détection et valeur **caviardée** |
| 3:00 | Application durcie | `kubectl run intrus --image=nginx:latest` puis `verify-hardening.sh` | refus à l'admission, 14/14 |
| 4:30 | Application | la boutique dans le navigateur | elle fonctionne malgré le refus réseau par défaut |
| 5:00 | Livraison | Argo CD à l'écran, puis §9 étapes 2 et 4 | l'image qui tourne est celle de la CI (même digest), le `scale` manuel est annulé |
| 6:00 | Détection | Grafana à l'écran, puis `replay-attacks.sh` | les alertes passent au rouge, une requête suivie de bout en bout |
| 8:00 | Réponse | `incident-exercise.sh` | confinement vérifié : compte suspendu, connexion refusée |

**Plans de secours :**
- la VM ne répond pas ou le réseau est lent : montrer les preuves enregistrées (`docs/evidence/`) et
  les exécutions de CI ;
- une commande échoue : passer à la ligne suivante du tableau et revenir sur la preuve écrite.
