---
title: "ShopCart (AmCart) : rapport de sécurité"
subtitle: "Projet DevSecOps · ING-5-SSIR · TEK-UP"
author: "Équipe <nom> : <membre 1>, <membre 2>, <membre 3>, <membre 4>"
date: "Brouillon du 2026-11-28"
lang: fr
---

> **Brouillon.** Les passages marqués ⬜ sont à compléter par l'équipe (noms, déclaration d'usage de
> l'IA). Les chiffres sont des ordres de grandeur, avec leurs limites (§6 du
> cahier). Les détails et les preuves sont dans le dépôt : chaque affirmation renvoie à un fichier, un
> commit ou une exécution de CI.

# 1. Objet et périmètre

**Application.** Boutique en ligne « ShopCart », construite sur le projet libre *AmCart* : deux
services .NET 8 (`UserService` : comptes, authentification JWT ; `ProductService` : catalogue,
panier, paiement, commandes), une interface React servie par nginx, PostgreSQL 16. L'application
d'origine était plutôt saine. Nous y avons **introduit** quatre failles (F1 à F4) et en avons trouvé
deux autres déjà présentes (F5, F6). Six constats supplémentaires (C1 à C7, sans C3 qui s'est révélé
un faux positif) sont apparus en cours de route, grâce aux contrôles.

**Chaîne outillée.**

| Maillon | Outil | Où |
|---------|-------|----|
| Intégration continue | GitHub Actions | `.github/workflows/ci.yml` |
| SAST | Semgrep 1.186.0 + règle maison | `.semgrep/` |
| Dépendances et images | Trivy 0.76.2 | job *Dependencies*, *Image* |
| Secrets | Gitleaks 8.30.1 + règles maison, historique complet | `.gitleaks.toml` |
| IaC | Trivy config | job *IaC* |
| DAST | OWASP ZAP 2.17.0 + tests de logique métier, cluster kind jetable | `tests/dast/` |
| Orchestration | Kubernetes 1.37 (minikube, Calico) | `deploy/k8s/base/` |
| Admission | Pod Security « restricted » + Kyverno 1.20 | `deploy/k8s/policies/` |
| Observabilité | Alloy, Loki 3.7, Grafana 13 | `deploy/k8s/monitoring/` |

**Cadre légal.** Tous les tests offensifs ont visé **uniquement nos propres instances** : le cluster
de la VM de l'équipe et des clusters jetables créés dans la CI (§6 du cahier).

# 2. Démarche

Le registre des failles (`docs/security/01-registre-des-failles.md`) a été **commité avant toute
correction** : l'historique Git le prouve, puisque son commit précède chaque `fix(security): Fx`. Pour
chaque faille, l'ordre a été le même :

1. **documenter** : emplacement, cause, impact, STRIDE, OWASP Top 10:2025, CWE ;
2. **démontrer** : un contrôle automatique la détecte et fait échouer le pipeline ;
3. **corriger** sur une branche dédiée, avec un **test de régression qui échoue avant** le correctif ;
4. **vérifier** : le même contrôle repasse au vert, et le DAST ne trouve plus la faille.

La branche `main` est protégée par un *ruleset* GitHub sans dérogation, y compris pour les
administrateurs : PR obligatoire, pas de force-push, contrôles requis. Toute modification, correctifs
compris, passe par le pipeline.

Le modèle de menace STRIDE (`02-modele-de-menace.md`) recense les flux : client vers passerelle,
passerelle vers services, services vers base. Il identifie les actifs à protéger : données
personnelles dans les commandes, clé de signature JWT, intégrité des prix. Chaque faille y est
rattachée.

# 3. Failles, correctifs et cartographie

| ID | Faille | OWASP 2025 | CWE | STRIDE | Détectée par | Correctif | Vérification |
|----|--------|------------|-----|--------|--------------|-----------|--------------|
| F1 | Injection SQL, recherche rapide (anonyme) | A05 Injection | 89 | I, T | SAST (règle maison) + DAST (erreur SQL sur `q`) | requête LINQ paramétrée, longueur ≤ 100 (`ed0b876`) | tests unitaires ; DAST : plus d'alerte avec preuve |
| F2 | IDOR sur `GET /orders/{id}` | A01 Broken Access Control | 639 | I | DAST authentifié (Bob lit la commande d'Alice : 200) | filtre de propriété dans la requête, 404 (`1b9a235`) | Bob : **200 → 404** |
| F3 | Prix fourni par le client | A06 Insecure Design | 472 | T | DAST (panier facturé 0,01 au lieu de 49,99) | prix retiré du contrat d'API, prix catalogue partout (`2466c80`) | **0,01 → 49,99** |
| F4 | `crypto-js` 4.1.1 (CVE-2023-46233) | A03 Supply Chain Failures | 1395 | — | SCA (CRITICAL corrigeable) | dépendance inutilisée retirée | job *Dependencies* vert |
| F5 | Clé JWT et mot de passe BDD en dur | A07 Authentication Failures | 798 | S, E | Gitleaks (règles maison), Trivy secret dans l'image | rotation, retrait des fichiers (PR #7), purge de l'historique | empreintes : secrets déployés ≠ valeurs publiées ; Gitleaks sur tout l'historique : 29 → 0 |
| F6 | Conteneur UI en root | A02 Security Misconfiguration | 250 | E | Trivy config + image, admission | nginx non privilégié, `securityContext`, Kyverno | job *Image ui* vert ; pod root refusé |
| C5 | Octet NUL : erreur 500 non gérée | A10 Mishandling of Exceptional Conditions | 248 | D | DAST (ZAP, après F1) | gestionnaire d'exception : 400 (PR #6) | 7 tests |
| C7 | Jetons à usage unique dans les journaux | A09 Logging and Alerting Failures | 532 | I, E | revue de code (mise en place des journaux) | ni lien, ni adresse, ni chaîne de requête journalisés | 9 tests + rejeu |

Constats d'environnement :
- C1 : image de base UI obsolète, 70 CVE, ramenées à 0 ;
- C2 : manifestes sans `securityContext`, corrigé ;
- C4 : faux positif de notre propre règle Gitleaks, corrigé ;
- C6 : suffixe DNS `localdomain` de la VM, services jamais prêts, corrigé par `ndots: 2` ;
- C8 : 5 CVE HIGH corrigeables apparues dans l'image de base .NET publiée, sans changement de notre
  code, corrigé par `apt-get upgrade` au build.

C1 et C8 illustrent la même leçon : une image « officielle » n'est pas une image à jour. Le scan
d'image doit tourner à chaque build et chaque semaine, d'où l'exécution hebdomadaire ajoutée au
pipeline.

**F4 est détectée mais pas exploitable** : la bibliothèque n'était appelée nulle part. Elle sert à
prouver que l'étape SCA bloque, et nous ne la comptons pas parmi les failles démontrées en dynamique.

**Le point le plus instructif est F5.** La clé était trop simple pour l'entropie minimale des règles
par défaut de Gitleaks : le scanner « standard » passait au vert avec une clé JWT publique dans le dépôt.
Il a fallu écrire des règles adaptées à nos formats (chaîne de connexion, clé `Jwt:Secret`). La
correction suit l'ordre imposé, **révoquer d'abord, purger ensuite** (`05-procedure-revocation-purge.md`) :

1. *Révoquer* : les secrets déployés sont générés aléatoirement au déploiement, hors du dépôt. Une
   comparaison d'empreintes, qui n'affiche jamais de valeur, montre qu'aucun ne correspond aux
   valeurs publiées. Le compte BDD exposé n'existe plus : chaque service a son propre rôle.
2. *Retirer* les valeurs des fichiers suivis : les services refusent désormais de démarrer sans
   secret, au lieu de démarrer avec une clé connue.
3. *Purger* l'historique, le 2026-11-28 (`docs/evidence/2026-11-28-purge-historique.md`) :
   - inventaire des 6 valeurs exposées, puis réécriture des 98 commits avec `git filter-repo` ;
   - double vérification avant le push : Gitleaks sur toutes les références (29 → 0) et la recherche
     de Git lui-même ;
   - force-push avec la protection de `main` désactivée **44 secondes** (EXC-004).
   
   Depuis, le pipeline de `main` est **entièrement vert** pour la première fois.

   Cette étape est pourtant la moins protectrice : les références de PR conservées par GitHub, les
   clones et surtout le **projet amont**, où F5 existait déjà, gardent les anciennes valeurs. C'est
   pourquoi la rotation passe avant.

   Notre premier essai de purge était d'ailleurs incomplet. Le marqueur de remplacement était lui-même
   détecté comme mot de passe par nos règles. La vérification l'a révélé **avant** le push : un
   contrôle qui vérifie le résultat vaut mieux qu'une procédure suivie à la lettre.

# 4. Les contrôles, maillon par maillon

## 4.1 Pipeline bloquant (§4.3)

Cinq contrôles bloquants, plus le DAST, convergent vers un job `security-gate` qui conditionne la
fusion. La politique (`03-politique-de-blocage.md`) justifie chaque seuil :

- **secrets : tolérance zéro** ;
- **dépendances et images** : HIGH/CRITICAL **corrigeables** seulement, car bloquer sur une CVE sans
  correctif ne fait que pousser à désactiver le contrôle ;
- **SAST** : sévérité ERROR ;
- **IaC** : HIGH/CRITICAL ;
- **CodeQL** : consultatif.

Les exceptions sont tracées dans un registre, avec responsable et date d'expiration : CRITICAL 7 jours
au plus, HIGH 30 jours.

La première exécution sur la base vulnérable a été **rouge pour les bonnes raisons**. Nous avons
vérifié chaque échec, un par un, avant de l'utiliser comme preuve : F1 par le SAST, F4 par le SCA,
F5 par Gitleaks et le scan d'images, F6 par l'IaC et le scan d'images
([CI #45490691771](https://github.com/NourHareth/ecommerce/actions/runs/45490691771)).

**Défaut trouvé dans notre propre porte.** Dans GitHub Actions, si un job requis échoue, le job qui en
dépend est *ignoré* (*skipped*), et GitHub compte un job ignoré comme **réussi**. Rendu obligatoire,
notre `security-gate` aurait laissé passer une PR dont un contrôle était rouge. La porte s'exécute
désormais toujours et vérifie elle-même chaque résultat (PR #8). La preuve tient en deux exécutions du
même jour, avec les mêmes trois contrôles en échec : la porte apparaît *skipped* avec l'ancien
workflow, *failure* avec le nouveau (`docs/evidence/2026-11-28-porte-de-securite-ignoree.md`). C'est
un exemple concret de « pipeline vert ≠ sécurité ».

## 4.2 Conteneurs (§4.1)

Images à utilisateur non-root (UID 1654 pour .NET, 101 pour nginx) et ports non privilégiés. La CI
vérifie à l'exécution, et pas seulement dans le Dockerfile, que le conteneur démarre en lecture
seule, sans capacité, avec `NoNewPrivs`, et que l'UID n'est pas 0. L'image UI est mise à jour au
build (`apk upgrade`), car l'image de base publiée était en retard sur les correctifs (C1).

## 4.3 Déploiement orchestré et durci (§4.5)

- **Moindre privilège** : un namespace par tier, aucun jeton de compte de service monté (sauf le
  collecteur de journaux, EXC-003), un rôle PostgreSQL par service propriétaire de sa seule base.
- **Contexte de sécurité** : non-root, `readOnlyRootFilesystem`, `drop: [ALL]`, pas d'élévation,
  seccomp `RuntimeDefault`, limites de ressources.
- **Réseau** : NetworkPolicy en refus par défaut dans chaque namespace, puis seulement les flux
  nécessaires (passerelle vers services, services vers base, DNS). La base n'a aucune sortie.
- **Admission, deux couches** : Pod Security « restricted » (natif) et une `ValidatingPolicy`
  Kyverno en mode *Deny* et *fail-closed*. Elle impose ce que PSA ne vérifie pas : système de
  fichiers en lecture seule, image épinglée (jamais `:latest`), limites, pas de jeton.
- **Preuve** : `deploy/scripts/verify-hardening.sh`, **14/14** contrôles. Il vérifie les rejets
  d'admission (avec un témoin accepté), les flux interdits bloqués, les flux autorisés ouverts, et
  la boutique joignable de bout en bout. Le script compte un `exec` en échec comme une erreur, pas
  comme un « bloqué » : une première version le faisait, ce qui aurait fabriqué de faux succès.

## 4.4 Tests dynamiques authentifiés (§4.6)

À chaque PR qui touche au code, la CI déploie le build dans un cluster kind **jetable**, avec les mêmes
manifestes durcis. Elle crée des comptes aux mots de passe aléatoires, puis lance :

1. des **tests de logique métier**, que ZAP ne sait pas faire (il ignore qu'Alice et Bob ne doivent
   pas voir leurs commandes respectives, et quel est le bon prix) ;
2. un **scan ZAP authentifié** des deux API, à partir de leur description OpenAPI.

| | Avant correctifs | Après correctifs |
|--|------------------|------------------|
| F1 (ZAP, avec preuve) | 1 injection confirmée sur `q` | 0 |
| F2 (Bob lit la commande d'Alice) | **200** | **404** |
| F3 (prix payé pour un article à 49,99) | **0,01** | **49,99** |
| Alertes ZAP bloquantes | 1 | 0 |

**Trois failles confirmées en dynamique**, puis plus retrouvées après correction : critère
d'acceptation atteint. ZAP a aussi produit **115 alertes « SQL Injection »**, dont **114 simples
déductions** sur des endpoints entièrement paramétrés, donc des faux positifs (EXC-002). Bloquer sur ces
114 alertes aurait rendu le contrôle inutilisable. Le blocage porte donc sur les alertes avec preuve,
et la limite est assumée : une injection aveugle réelle passerait ce filtre. Elle est couverte par la
règle SAST et la revue de code. Le scan après correctifs a révélé C5 (octet NUL : erreur 500), corrigé
à son tour.

## 4.5 Observabilité, détection et réponse (§4.7)

- **Journaux structurés** : une ligne JSON par requête et par événement de sécurité.
  - nginx génère un **identifiant de corrélation**, que les services reprennent, renvoient au client
    et transmettent entre eux. Une action utilisateur se suit donc de bout en bout.
  - Ni la chaîne de requête, ni jeton, ni mot de passe, ni adresse e-mail ne sont écrits : la mise en
    place a d'ailleurs révélé C7.
  - Une tentative d'injection est journalisée avec le paramètre visé et le type de motif, **sans la
    valeur**.
- **Collecte sans privilège** : Alloy lit les journaux par l'API Kubernetes, sans DaemonSet privilégié
  ni `hostPath`, ce qui garde toute la pile sous Pod Security « restricted ».
- **Trois règles de détection** (LogQL, évaluées toutes les 15 s par Loki) :
  - tentative d'injection ;
  - énumération de commandes d'autrui, le type d'attaque de F2 ;
  - force brute sur un compte.
- **Tableau de bord Grafana** : compteurs, événements récents, suivi d'une requête par son identifiant.
- **Plan de réponse** (`06-plan-reponse-incident.md`) :
  - rôles et niveaux de gravité ;
  - les cinq phases, avec les commandes exactes : préservation des preuves avec empreintes,
    suspension de compte, révocation de sessions, rotation de la clé JWT, retour arrière ;
  - un scénario par règle, relié à l'alerte par son `runbook_url`.
- **Vérification** : `tests/detection/replay-attacks.sh` rejoue les trois attaques, puis vérifie :
  - que l'identifiant de corrélation apparaît dans le journal de la passerelle et dans celui du service ;
  - que les événements sont enregistrés ;
  - qu'aucune charge, adresse ou jeton n'apparaît dans **aucun** journal ;
  - que les trois alertes passent à *firing*.

**Résultat sur la VM le 2026-11-28** (`docs/evidence/2026-11-28-detection-et-incident.md`) :
- rejeu : **10 vérifications sur 10** ; les trois alertes passent de « aucune » à *firing* en une dizaine
  de secondes ;
- recherche dans **tous** les journaux AmCart : aucune charge, aucune adresse, aucun jeton ;
- exercice d'incident (scénario B) déroulé de bout en bout : tri SEV-3 à partir des journaux, preuves
  exportées avec empreintes SHA-256, compte suspendu, sessions révoquées, puis connexion avec les
  **bons** identifiants refusée (401) ;
- `verify-hardening.sh` toujours à 14/14 avec la pile d'observabilité.

# 5. Résultats chiffrés (ordres de grandeur)

| Mesure | Valeur | Limite de la mesure |
|--------|--------|---------------------|
| Failles démontrées en dynamique | 3 (F1, F2, F3) + C5 | F5 et F6 démontrées en statique et à l'admission |
| Tests unitaires | 95, tous verts | ils couvrent les chemins corrigés, pas toute l'application |
| Contrôles de durcissement | 14/14 | un seul nœud ; le trafic par `port-forward` contourne les NetworkPolicies |
| Rejeu d'attaques et détection | 10/10, 3 alertes sur 3 déclenchées | motifs classiques, seuils de démonstration, pas de trafic réel |
| Alertes ZAP « SQL Injection » | 115, dont 114 faux positifs | ZAP ne voit que les endpoints décrits par OpenAPI |
| Vulnérabilités de l'image UI | 70 → 0 corrigeables | à la date du scan ; de nouvelles CVE apparaissent chaque semaine |

# 6. Réflexion critique : ce que nos contrôles ne prouvent pas

- **Un pipeline vert ne prouve pas l'absence de faille.** Il prouve l'absence de ce que nos règles
  savent reconnaître. Les règles Semgrep du registre n'ont pas vu F1 : il a fallu une règle maison.
  Gitleaks n'a pas vu F5 : il a fallu des règles maison. Ce qui n'a pas de règle passe.
- **Le DAST ne voit que ce qu'on lui montre** : les endpoints décrits par OpenAPI, avec un compte de
  test. Les failles de logique ne sont trouvées que là où nous avons écrit un test (F2, F3). Les
  autres ressources par identifiant (adresses, avis) n'ont pas de test équivalent.
- **Le contrôle lui-même peut être faux.** Notre porte de sécurité aurait laissé passer un échec (job
  ignoré compté comme réussi). Notre script de vérification réseau a d'abord compté une commande en
  échec comme un blocage réussi. Nous ne les avons trouvés qu'en essayant de faire échouer nos propres
  contrôles.
- **Un contrôle consultatif que personne ne lit ne protège rien.** CodeQL avait signalé dès le 23/11
  la journalisation des liens de réinitialisation (C7), cinq jours avant que nous la trouvions en revue
  de code. En mode consultatif, personne n'avait trié ses alertes. À l'inverse, il n'a pas signalé le
  vrai risque restant côté navigateur : les jetons conservés dans `localStorage`.
- **La détection est partielle.** Elle lit la chaîne de requête et le chemin, pas les corps JSON. Elle
  reconnaît des motifs courants, pas les variantes obscurcies. Aucune alerte ne part vers une
  astreinte : quelqu'un doit regarder Grafana. Les journaux vivent dans le cluster qu'ils
  surveillent.
- **La purge de l'historique ne protège presque rien.** Clones, forks, caches et références de PR
  gardent les secrets, et le projet amont aussi. Seule la rotation protège vraiment.
- **Disponibilité de la CI.** GitHub a suspendu Actions sur notre fork pendant plusieurs jours, pour
  usage excessif : la DAST complète tournait deux fois par fusion. Sans CI, aucun contrôle ne
  s'exécute et rien ne peut être fusionné. Un contrôle bloquant suppose une CI disponible. Nous avons
  réduit la consommation sans affaiblir les contrôles (PR #8).
- **Environnement de laboratoire** : un nœud, `port-forward` sans TLS, Secrets Kubernetes en base64
  dans etcd non chiffré. Ce sont des simplifications assumées, pas un état de production.

# 7. Déclaration d'usage de l'IA

Conformément au §6 du cahier, nous déclarons l'usage d'un assistant d'IA (Claude, d'Anthropic, via
Claude Code) :

- **Ce qu'il a produit** : une grande partie du code de correction et des tests, les workflows de
  CI, les manifestes Kubernetes et la politique Kyverno, la pile d'observabilité, les scripts de
  test (DAST, durcissement, rejeu) et les premières versions des documents de `docs/security/` et de
  ce rapport.
- **Ce que nous avons validé** : ⬜ *à compléter par l'équipe, honnêtement.* Par exemple : relecture
  de chaque PR, compréhension des correctifs, exécution des démonstrations, décisions (outils, seuils,
  fusions, purge), vérification des preuves.
- **Ce que l'outil a mal fait et que nous avons corrigé** : un premier brouillon de la procédure de
  purge recopiait les secrets exposés (repéré avant commit) ; un script de vérification comptait un
  échec comme un succès ; une fusion a été tentée sans accord explicite et bloquée par les
  permissions.

# Annexes : documents de référence

| Document | Contenu |
|----------|---------|
| `docs/security/01-registre-des-failles.md` | failles, constats, suivi avec liens vers les commits et la CI |
| `docs/security/02-modele-de-menace.md` | modèle STRIDE |
| `docs/security/03-politique-de-blocage.md` | seuils, exceptions, ce que le pipeline ne prouve pas |
| `docs/security/04-registre-des-exceptions.md` | EXC-001 à EXC-003 |
| `docs/security/05-procedure-revocation-purge.md` | F5 : révoquer, retirer, purger |
| `docs/security/06-plan-reponse-incident.md` | plan de réponse à incident |
| `deploy/README.md` | déploiement durci, observabilité |
| `docs/evidence/` | preuves datées (sorties de scripts, résultats DAST) |
