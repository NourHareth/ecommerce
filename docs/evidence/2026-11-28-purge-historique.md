# 2026-11-28 · F5, étape 3 : purge de l'historique Git

**Ordre respecté :** révocation le 2026-11-24/25 (`2026-11-25-rotation-secrets.txt`), retrait des fichiers
(PR #7), **puis** purge. Aucune valeur exposée n'est reproduite dans ce document ni dans les sorties
ci-dessous : les outils n'affichaient que des comptages, des longueurs et des noms de fichiers.

## Inventaire avant la purge (copie miroir, toutes les références)

```
refs : 9 refs/heads, 14 refs/pull
Gitleaks (git, --log-opts=--all) : 29 résultats
     14 db-connection-string-password
      7 jwt-signing-secret
      8 postgres-password-variable
valeurs distinctes : 6 (longueurs : 16 14 67 15 16 36)
fichiers concernés dans l'historique : 15
  src/Services/*/appsettings*.json, src/Services/*/kubernetes/base/secret.yaml,
  src/Databases/postgres/{docker-compose.yml,.env.example,kubernetes/base/secret.yaml},
  infra/ec2/.env.example, documentation de déploiement (5 fichiers), docs/DEMO.md (*)
```
(*) faux secret de démonstration ajouté par erreur dans le guide de démo (PR #12) : il déclenchait
la règle `jwt-signing-secret`. Il est purgé comme les autres, et la démo génère désormais sa valeur à
l'exécution.

## Réécriture

- Outil : git-filter-repo 2.47.0, roue PyPI, SHA-256 vérifié : `gfr.whl: OK`.
- Sauvegarde complète avant toute modification : `git bundle --all` (2,6 Mo), supprimée après la
  vérification en CI.
- Remplacement de chaque valeur par `<REMOVED_SECRET>`, les plus longues d'abord : 98 commits réécrits.

**Premier essai rejeté avant le push**, grâce à la vérification : 22 résultats restants.
- 17 venaient du premier marqueur sans chevrons, lui-même détecté comme mot de passe par nos règles.
- 5 venaient de valeurs imbriquées remplacées dans le mauvais ordre.

Deuxième essai, repris depuis la sauvegarde intacte :

```
Gitleaks (git, --log-opts=--all) : gitleaks exit=0, findings after: 0
git log --all -S<valeur>, pour chacune des 6 valeurs : 0 commit
main : 04e629b -> bd4b162
```

## Push (depuis le poste, ruleset désactivé le temps du push : EXC-004)

```
2026-11-28T19:33:27Z ruleset enforcement=disabled
push exit=0
 + c54b837...723bf51 ci/reduce-actions-usage -> ci/reduce-actions-usage (forced update)
 + 612965c...c4ed0c6 docs/dast-after-fixes -> docs/dast-after-fixes (forced update)
 + 563c33c...ce1bba9 docs/rapport-securite -> docs/rapport-securite (forced update)
 + 58df3e9...5bfeeeb docs/readme-demo -> docs/readme-demo (forced update)
 + 062bda5...cc9829c feat/observability -> feat/observability (forced update)
 + 7fa2452...4b2e710 fix/C5-control-chars -> fix/C5-control-chars (forced update)
 + 2fb4107...a5d5bea fix/C8-dotnet-base-image -> fix/C8-dotnet-base-image (forced update)
 + 8a02885...fbd5ff1 fix/F5-remove-secrets -> fix/F5-remove-secrets (forced update)
 + 04e629b...bd4b162 main -> main (forced update)
2026-11-28T19:34:11Z ruleset enforcement=active
```

## Vérification après la purge

- **Pipeline de `main` entièrement vert pour la première fois** :
  [CI #46181859796](https://github.com/NourHareth/ecommerce/actions/runs/46181859796).
  Le job *Secrets* (Gitleaks sur tout l'historique), SAST, les dépendances, l'IaC, les trois images et
  la *Security gate* sont tous en succès ; le DAST est ignoré par décision du job `plan` (push sur `main`).
- Clone du poste et clone de déploiement de la VM réalignés, `reflog expire` + `gc` faits : 0 commit
  contenant une valeur (`git log --all -S`).
- Dossiers de travail de la purge supprimés, sur la VM et sur le poste : valeurs, remplacements,
  rapports non caviardés, sauvegarde.
- 29 identifiants de commit cités dans la documentation mis à jour, d'après la table
  `filter-repo/commit-map`.

## Limites (voir aussi `docs/security/05-procedure-revocation-purge.md`)

- Les 14 références `refs/pull/*` de GitHub pointent encore vers l'ancienne histoire. Seul le support
  GitHub peut les supprimer.
- F5 existait dans le projet amont `saurabhnagp/ecommerce` : les valeurs y restent publiques.
- Sur le poste, des références locales de points de reprise de l'outil d'IA (`refs/agents/…`) gardent
  l'ancienne histoire. Elles ne sont jamais poussées (le push ne concerne que `refs/heads/*`). Ne jamais
  utiliser `git push --mirror` depuis ce clone.
- L'ancien clone `~/ecommerce` de la VM n'a pas été modifié (changements non commités de l'équipe) : à
  recloner.

**C'est pourquoi la rotation (étape 1) reste la vraie protection :** toutes ces copies contiennent des
valeurs qui ne donnent plus accès à rien.
