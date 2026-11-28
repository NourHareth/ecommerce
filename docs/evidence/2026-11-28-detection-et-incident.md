# 2026-11-28 · Détection d'attaques et exercice de réponse à incident (§4.7)

**Environnement :** VM de l'équipe, minikube (profil `amcart`, Kubernetes 1.37, Calico), branche
`feat/observability` (`438b490`), images applicatives étiquetées `1a30a7a06215`. Pile d'observabilité :
Alloy v1.22.0, Loki 3.7.11, Grafana 13.2.6, déployée par `deploy/scripts/deploy-monitoring.sh`.
Commandes : `tests/detection/replay-attacks.sh` puis `tests/detection/incident-exercise.sh`.

Critère d'acceptation visé (§9) : *une attaque apparaît dans la télémétrie et déclenche votre plan de réponse*.

---

# Partie 1 : rejeu des attaques et détection

Cible : déploiement de test (minikube, VM). Démarrage du rejeu : run 1795886874.

Alertes actives **avant** le rejeu : aucune.

## A. Tentative d'injection (recherche produit)

| Requête | Statut | Correlation ID |
|---|---|---|
| A1 (motif 1) | 200 | `aed197084dc14ada24914ca20dc89203` |
| A2 (motif 2) | 200 | `3e315401254a5a7fdc8720d4117a2e2f` |
| A3 (motif 3) | 200 | `86724ef3320c80a4e2a30b168bda1cfd` |

## B. Énumération de commandes

Bob demande la commande d'Alice puis 5 identifiants aléatoires. Statuts : `404 404 404 404 404 404`.
Correlation ID de la première requête : `535674569cfc4888d0bd512ef06f138f`.

## C. Force brute sur un compte

12 connexions avec un mauvais mot de passe sur le même compte. Statuts :` 401 401 401 401 401 401 401 401 401 401 401 401`.

## Vérifications

| Résultat | Vérification |
|---|---|
| PASS | B: every foreign order lookup answered 404, F2 fix holds (got:404 404 404 404 404 404) |
| PASS | A1: correlation ID `aed197084dc14ada24914ca20dc89203` found in the gateway log (1 line) and the product-service log (2 lines: request + security event) |
| PASS | A: 3 injection_attempt events recorded (expected 3) |
| PASS | B: access_denied event carries the correlation ID of bob's request |
| PASS | C: 12 auth_failed events recorded (expected 12) |
| PASS | No payload, e-mail address or token in the logs (5 values searched in every AmCart namespace) |
| PASS | Alert AmcartInjectionAttempt: firing since 2026-11-28T17:28:03.310336841Z (severity high, value 3e+00) |
| PASS | Alert AmcartOrderEnumeration: firing since 2026-11-28T17:28:03.310336841Z (severity high, value 6e+00) |
| PASS | Alert AmcartLoginBruteForce: firing since 2026-11-28T17:28:03.310336841Z (severity medium, value 1.2e+01) |

## Suite

Une alerte qui passe à *firing* déclenche le plan de réponse :
`docs/security/06-plan-reponse-incident.md` (un scénario par règle, lien `runbook_url` dans l'alerte).

---

# Partie 2 : exercice de réponse à incident

Environnement de test (minikube, VM). Attaque rejouée par `tests/detection/replay-attacks.sh`,
plan suivi : `docs/security/06-plan-reponse-incident.md`, scénario B. Heures en UTC.

| Heure | Phase / action | Résultat |
|-------|----------------|----------|
| 17:28:05 | Détecter | alerte `AmcartOrderEnumeration` *firing* depuis 17:28:03, valeur 6e+00, utilisateur `bd8973e0-1ad3-4409-a6ad-3698f2c8152b` |
| 17:28:06 | Trier | 6 refus pour cet utilisateur en 15 min, 0 lecture réussie de `/api/v1/orders/{id}` → **SEV-3** (aucune commande lue avec succès : tentative bloquée par le correctif de F2) |
| 17:28:06 | Préserver | journaux de l'utilisateur (12 lignes), 7 pods et leurs empreintes d'images exportés ; `SHA256SUMS` calculé |
| 17:28:06 | Contenir | compte passé à `suspended`, 2 jeton(s) de renouvellement révoqué(s) |
| 17:28:06 | Contenir (vérification) | connexion avec les **bons** identifiants du compte → HTTP 401 (attendu 401) |
| 17:28:06 | Éradiquer | cause déjà corrigée (F2, `dcbc2d9`) : la propriétaire lit sa commande → 200, un autre compte → 404. Pas de nouveau correctif |
| 17:28:06 | Rétablir | aucun service à rétablir ; compte de test laissé suspendu (un compte légitime serait réactivé après échange avec son titulaire) |

## Bilan

- **Gravité retenue : SEV-3.** Détection, tri, préservation et confinement enchaînés en quelques secondes,
  parce que l'exercice est scripté ; en conditions réelles, le délai dépend de la personne qui surveille
  Grafana : aucune notification ne part (limite connue du plan, §5).
- Les preuves (`evidence/`) ne contiennent ni mot de passe, ni jeton, ni adresse e-mail (C7).
- Le jeton d'accès déjà émis reste valide **15 minutes au plus** après la suspension : le service
  produit ne consulte pas le statut du compte. Accepté pour ce laboratoire ; amélioration identifiée :
  durée de vie plus courte ou liste de révocation.

## Retour d'expérience

- La règle a vu l'attaque dès la 5e commande refusée, avec l'identifiant de l'utilisateur dans l'alerte :
  pas besoin de chercher qui agit.
- Il manquait le moyen de vérifier le confinement avec les vrais identifiants du compte de test :
  `seed.sh` les conserve désormais (fichier 600, jetable, jamais commité).
- À ajouter : une règle « un même client sur beaucoup de comptes » (bourrage d'identifiants), signalée
  au scénario C du plan.

Empreintes des pièces préservées pendant l'exercice (`evidence/`, conservées sur la VM, hors dépôt) :

```
607deeca6ae657f98e2601289f537589892f2cd6e1afc63c2efe0e89c270e835  loki-user.json
66f860e1326d52aa94175784badf6bacd10b4908d5ca8efcc1b931e6613828d8  pods.txt
71dbaf43cc86a6799a6f3bd999c32a306f932aa649cd81100f3d61c1e856bcf4  images.txt
```

---

# Partie 3 : le durcissement tient avec la pile d'observabilité

Le même jour, après le déploiement de la nouvelle version et de `amcart-monitoring` :

```
== A. Admission control ==================================================
  PASS  root + privileged pod (blocked by Pod Security Admission) was rejected
        violates PodSecurity "restricted:latest": privileged (container "c" must not set securityContext.privileged=true), allowPrivilegeEscalation != false (container "c" must set securityContext.allowPrivilegeEscalation=false), unrestricted capabilities (container "c" must set securityContext.capabilities.drop=["ALL"]), runAsNonRoot != true (pod or container "c" must set securityContext.runAsNonRoot=true), runAsUser=0 (container "c" must not set runAsUser=0), seccompProfile (pod or container "c" must set securityContext.seccompProfile.type to "RuntimeDefault" or "Localhost")
  PASS  PSA-compliant pod with :latest image, writable root FS, no limits (blocked by Kyverno) was rejected
        R4 read-only root filesystem: set securityContext.
  PASS  non-hardened Deployment (Kyverno autogen rule) was rejected
        R1 non-root: set securityContext.
  PASS  hardened pod admitted (positive control)

== B. Network segmentation ===============================================
  PASS  all deployments Available
  PASS  ui-7c88d954b9-fgzvz -> user-service.amcart-services.svc.cluster.local:8080 allowed (needed)
  PASS  ui-7c88d954b9-fgzvz -> product-service.amcart-services.svc.cluster.local:8080 allowed (needed)
  PASS  ui-7c88d954b9-fgzvz -> postgres.amcart-databases.svc.cluster.local:5432 blocked
  PASS  ui-7c88d954b9-fgzvz -> 1.1.1.1:443 blocked
  PASS  postgres-65b9b6fd58-vxlkj -> product-service.amcart-services.svc.cluster.local:8080 blocked
  PASS  postgres-65b9b6fd58-vxlkj -> 1.1.1.1:443 blocked

== C. Application still reachable after segmentation =====================
  PASS  GET / (SPA) = 200
  PASS  GET /api/v1/products = 200 (ui -> product-service -> postgres)
  PASS  GET /health = 200 (ui -> user-service -> postgres)

Result: 14 passed, 0 failed
```

**L'exception EXC-003 reste étroite** (essai à blanc côté serveur, rien n'est créé) :

```
token + SA "default" in amcart-monitoring -> R7 service account token: set automountServiceAccountToken: false (...). Only exception: the log collector (EXC-003).
token + SA "alloy"   in amcart-monitoring -> created (server dry run)
```

**Grafana :**
- datasource Loki « Data source successfully connected » ;
- tableau de bord « AmCart · Sécurité » provisionné ;
- les 3 règles Loki sont visibles dans *Alerting* ;
- l'API refuse l'accès anonyme (HTTP 401).

**IaC :** `trivy config` sur `deploy/k8s/monitoring` ne remonte aucun résultat HIGH ou CRITICAL. Restent
seulement MEDIUM KSV-0125 (registre d'images non restreint) et LOW KSV-0020/0021 (UID/GID ≤ 10000,
ceux des images officielles).

## Ce que cette preuve ne montre pas

- Les seuils sont bas, pour la démonstration : ils n'ont pas été mesurés sur du trafic réel.
- L'exercice est scripté : il prouve que les étapes du plan sont exécutables et vérifiables, pas le
  délai de réaction d'une personne, qui dépend de qui surveille Grafana (aucune notification ne part).
- Les motifs d'injection testés sont des formes classiques, pas des variantes obscurcies. Les corps
  JSON ne sont pas inspectés.