# ShopCart (AmCart) : projet DevSecOps

Projet du module DevSecOps (ING-5-SSIR, TEK-UP), thème **ShopCart** : une boutique en ligne qui
possède une vraie surface d'attaque, et à laquelle on applique une démarche de sécurité complète et
automatisée, de l'analyse du code jusqu'à la détection d'incidents en exécution.

La base est le projet libre [AmCart](https://github.com/saurabhnagp/ecommerce) : deux services .NET 8,
une interface React servie par nginx, PostgreSQL 16. Nous y avons **introduit** quatre failles (F1 à F4),
trouvé deux failles déjà présentes (F5, F6), puis corrigé et tracé chacune.

## Ce que le dépôt démontre

| Exigence (cahier des charges) | Où | Preuve |
|-------------------------------|----|--------|
| §4.1 Conteneurs : multi-étapes, non-root, sans secret | `src/**/Dockerfile` | jobs *Image* (scan + test d'exécution non-root, lecture seule) |
| §4.2 Failles documentées **avant** correction, STRIDE, OWASP Top 10:2025 | `docs/security/01`, `02` | historique Git : le registre précède chaque `fix(security)` |
| §4.3 Étape de sécurité **bloquante**, 5 contrôles + politique écrite | `.github/workflows/ci.yml`, `docs/security/03` | première exécution rouge pour F1, F4, F5, F6 |
| §4.4 Secrets à l'exécution, « révoquer d'abord, purger ensuite » | `deploy/scripts/deploy.sh`, `docs/security/05` | `docs/evidence/2026-11-25-rotation-secrets.txt` |
| §4.5 Kubernetes durci : moindre privilège, refus réseau par défaut, admission | `deploy/k8s/` | `deploy/scripts/verify-hardening.sh` : 14/14 |
| §4.6 DAST authentifié après déploiement, failles confirmées puis disparues | job *DAST*, `tests/dast/` | F2 : 200 → 404, F3 : 0,01 → 49,99 |
| §4.7 Journaux structurés, détection, plan de réponse | `deploy/k8s/monitoring/`, `docs/security/06` | `docs/evidence/2026-11-28-detection-et-incident.md` |
| Livraison continue (GitOps) : l'image déployée est celle qui a été scannée, et elle est signée | jobs *Release* de `ci.yml`, `deploy/gitops/` | `docs/evidence/2026-11-29-premiere-livraison-gitops.md` : digests identiques de la CI au pod, `selfHeal` en 2 s |

**Pour tout vérifier soi-même, étape par étape : [`docs/DEMO.md`](docs/DEMO.md).**

## Architecture

```
              Kubernetes (minikube, Calico), un namespace par tier, Pod Security « restricted » + Kyverno
 ┌──────────────── amcart-web ────────────────┐   ┌──────────── amcart-services ─────────────┐
 │ ui : nginx non-root, SPA + passerelle /api  │──▶│ user-service (.NET 8) ──▶ product-service │
 │ génère le X-Correlation-ID, journal JSON     │   │ (.NET 8), un rôle PostgreSQL par service  │
 └──────────────────────────────────────────────┘   └───────────────────┬──────────────────────┘
                                                                         ▼
                                               ┌──────── amcart-databases ────────┐
                                               │ PostgreSQL 16, aucune sortie réseau │
                                               └────────────────────────────────────┘
 ┌──────────────────────────────── amcart-monitoring ─────────────────────────────────┐
 │ Alloy (lit les journaux par l'API) ─▶ Loki (stockage + 3 règles de détection) ─▶ Grafana │
 └─────────────────────────────────────────────────────────────────────────────────────┘
 Chaque namespace : NetworkPolicy « tout refuser » puis seulement les flux nécessaires.
```

**Pipeline (GitHub Actions)** : build et tests → SAST (Semgrep + règle maison) → dépendances (Trivy) →
secrets sur tout l'historique (Gitleaks + règles maison) → IaC (Trivy config) → images (Trivy + tests
d'exécution) → **DAST** dans un cluster kind jetable (ZAP authentifié + tests de logique métier) →
`Security gate`. `main` est protégée : PR obligatoire, contrôles requis, aucune dérogation.

**Livraison (GitOps, modèle « pull »)** : après chaque fusion sur `main`, et seulement si la
`Security gate` est verte, les jobs *Release* exécutent :
1. construction de chaque image, **une seule fois** ;
2. scan Trivy, avec les seuils de la PR ;
3. push sur `ghcr.io`, et récupération du **digest** ;
4. signature cosign *keyless*, liée à l'identité du workflow de `main` ;
5. écriture des digests sur la branche `deploy/vm`.

Argo CD, **dans** le cluster, applique cette branche. Il annule toute modification manuelle
(`selfHeal`) et ne peut créer ni Secret ni droit RBAC. La CI n'a aucun accès au cluster.

## Failles et constats

| ID | Faille | OWASP 2025 | État |
|----|--------|------------|------|
| F1 | Injection SQL, recherche rapide | A05 | corrigée, vérifiée (tests, SAST, DAST) |
| F2 | IDOR sur les commandes | A01 | corrigée, vérifiée (DAST : 200 → 404) |
| F3 | Prix fourni par le client | A06 | corrigée, vérifiée (DAST : 0,01 → 49,99) |
| F4 | Dépendance vulnérable `crypto-js` 4.1.1 | A03 | corrigée (retirée) |
| F5 | Clé JWT et mot de passe BDD en dur | A07 | révoqués, retirés des fichiers, **historique purgé** (Gitleaks : 0 sur tout l'historique) |
| F6 | Conteneur UI en root | A02 | corrigée (image + Kubernetes + admission) |
| C1–C8 | Constats apparus en cours de route (image obsolète, NUL → 500, jetons dans les journaux, CVE de l'image .NET…) | — | détail et suivi : `docs/security/01-registre-des-failles.md` |

## Démarrer (VM Linux avec Docker)

```bash
minikube start -p amcart --driver=docker --container-runtime=containerd \
  --kubernetes-version=v1.37.0 --cni=calico --cpus=4 --memory=5g
git clone https://github.com/NourHareth/ecommerce.git ~/amcart && cd ~/amcart
deploy/scripts/deploy.sh               # images, secrets générés hors dépôt, manifestes durcis
deploy/scripts/install-kyverno.sh      # contrôle d'admission (version et empreinte épinglées)
deploy/gitops/install-argocd.sh        # ensuite, chaque fusion sur main est livrée automatiquement
deploy/scripts/deploy-monitoring.sh    # Alloy, Loki, Grafana
deploy/scripts/verify-hardening.sh     # 14 vérifications : admission, réseau, application joignable
kubectl -n amcart-web port-forward svc/ui 8080:8080                  # la boutique
kubectl -n amcart-monitoring port-forward svc/grafana 3000:3000      # Grafana (admin, mot de passe dans ~/.config/amcart/secrets.env)
```

La livraison automatique a besoin, une fois, de deux réglages sur GitHub :
- l'environnement `ghcr-publish`, réservé à `main`, avec son secret `GHCR_TOKEN` ;
- les paquets `amcart-*` passés en public.

Voir [`deploy/README.md`](deploy/README.md) §7.

## Structure

```
.github/workflows/   ci.yml (pipeline bloquant), codeql.yml (consultatif)
.github/rulesets/    protection de main (versionnée)
.semgrep/ .gitleaks.toml trivy-secret.yaml .trivyignore.yaml   règles et exceptions des contrôles
src/                 services .NET (+ tests de régression sécurité), interface React + nginx
deploy/              manifestes Kubernetes, politique Kyverno, supervision, Argo CD (gitops/), scripts
tests/dast/          tests dynamiques (amorçage, logique métier, ZAP)
tests/detection/     rejeu d'attaques et exercice de réponse à incident
docs/security/       registre des failles, modèle de menace, politique, exceptions, procédures
docs/evidence/       preuves datées (sorties de scripts, résultats CI)
docs/rapport/        rapport de sécurité
```

## Documents

| Document | Contenu |
|----------|---------|
| [`docs/security/01-registre-des-failles.md`](docs/security/01-registre-des-failles.md) | chaque faille : emplacement, cause, impact, correctif, preuve |
| [`docs/security/02-modele-de-menace.md`](docs/security/02-modele-de-menace.md) | modèle STRIDE |
| [`docs/security/03-politique-de-blocage.md`](docs/security/03-politique-de-blocage.md) | ce qui casse le build, pourquoi, exceptions, ce que le pipeline ne prouve pas |
| [`docs/security/04-registre-des-exceptions.md`](docs/security/04-registre-des-exceptions.md) | exceptions tracées, avec échéance |
| [`docs/security/05-procedure-revocation-purge.md`](docs/security/05-procedure-revocation-purge.md) | F5 : révoquer, retirer, purger |
| [`docs/security/06-plan-reponse-incident.md`](docs/security/06-plan-reponse-incident.md) | plan de réponse à incident |
| [`deploy/README.md`](deploy/README.md) | déploiement durci et observabilité, en détail |
| [`docs/DEMO.md`](docs/DEMO.md) | tests et démonstration pas à pas |
| [`CONTRIBUTING.md`](CONTRIBUTING.md) | branches, PR, où ranger tests et preuves |

## Limites connues

Environnement de laboratoire, assumé comme tel : un seul nœud, accès par `port-forward` sans TLS,
Secrets Kubernetes non chiffrés au repos, alertes visibles dans Grafana mais sans notification. Les
images sont signées, mais l'admission ne **vérifie** pas encore cette signature. Le
détail, et ce que nos contrôles ne prouvent **pas**, est dans la politique de blocage (§5) et le rapport.

## Origine et documents hérités

Les dossiers `docs/dars/`, `docs/diagrams/` et `docs/images/` viennent du projet AmCart d'origine. Ils
décrivent une cible AWS (EKS, MongoDB, Elasticsearch, Redis) qui **n'est pas** celle de ce projet :
nous déployons sur Kubernetes local, avec PostgreSQL seulement.

Usage d'outils d'IA : déclaré dans le rapport (§7), conformément au cahier des charges.
