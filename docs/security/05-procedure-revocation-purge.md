# F5 : procédure « révoquer d'abord, purger ensuite » (§4.4)

**Ordre imposé :** rendre d'abord le secret inutile, puis seulement le retirer de l'historique. Purger
d'abord ne protège de rien : le secret a déjà été lu, cloné, mis en cache ou forké. Tant qu'il est
valide, l'effacer ne fait que masquer le problème.

Secrets concernés (F5) : la clé de signature JWT (HS256) et le mot de passe PostgreSQL `amcart`,
présents dans `appsettings*.json`, les manifestes Kubernetes, `.env.example`, `docker-compose.yml` et
plusieurs documents, depuis le premier commit.

## Étape 1 : révoquer (fait)

| Action | Preuve |
|--------|--------|
| Nouveaux secrets générés aléatoirement au déploiement (`openssl rand`), stockés hors dépôt (mode 600), injectés comme Secrets Kubernetes | `deploy/scripts/deploy.sh` |
| Les secrets déployés diffèrent des valeurs exposées ; le compte BDD exposé n'existe plus (un rôle par service) | `docs/evidence/2026-11-25-rotation-secrets.txt` |
| La CI (DAST) génère des secrets neufs à chaque exécution | job *DAST*, `SECRETS_FILE` dans `$RUNNER_TEMP` |
| À faire par l'équipe : arrêter le conteneur de test `amcart-postgres` de la VM, supprimer les anciennes images ECR | hors dépôt |

## Étape 2 : retirer des fichiers suivis (fait : PR #7, `8c8e00c`)

- Plus de chaîne de connexion ni de `Jwt:Secret` dans `appsettings*.json`. Les services refusent de
  démarrer sans ces valeurs (échec immédiat plutôt que démarrage avec une clé connue).
- `POSTGRES_PASSWORD` est obligatoire dans le `docker-compose` local ; la documentation utilise des
  marqueurs `<POSTGRES_PASSWORD>` et `<JWT_SECRET>`.
- Vérification : Gitleaks en mode `dir` ne trouve rien, les règles de secrets de Trivy non plus. Les
  jobs *Image user/product* deviennent verts.

## Étape 3 : purger l'historique (faite le 2026-11-28, avec l'accord du propriétaire)

Prérequis : les étapes 1 et 2 sont fusionnées, et GitHub Actions fonctionne pour vérifier le résultat
en CI. Les PR encore ouvertes peuvent le rester : toutes les branches sont réécrites de la même façon.

```bash
umask 077   # tout ce dossier contient les valeurs exposées : hors dépôt, supprimé à la fin

# 1. Copie miroir de travail (jamais dans le clone habituel), plus une sauvegarde complète
git clone --mirror https://github.com/NourHareth/ecommerce.git ecommerce.git
git -C ecommerce.git bundle create ../sauvegarde.bundle --all

# 2. Inventaire : Gitleaks sur TOUTES les références, rapport JSON non caviardé (fichier local, jamais
#    affiché), d'où l'on tire la liste exacte des valeurs exposées
docker run --rm -v "$PWD/ecommerce.git:/repo" -v "$PWD/gitleaks.toml:/cfg.toml" -v "$PWD:/out" \
  zricethezav/gitleaks:v8.30.1 git /repo --config /cfg.toml --log-opts="--all" \
  --report-format json --report-path /out/avant.json
jq -r '[.[].Secret] | unique | .[]' avant.json > valeurs.txt

# 3. Remplacement : les valeurs LES PLUS LONGUES d'abord (une valeur peut en contenir une autre), par
#    un marqueur que notre propre configuration Gitleaks ignore (allowlist <[A-Z0-9_]+>)
awk '{print length($0) "\t" $0}' valeurs.txt | sort -rn | cut -f2- \
  | sed 's/$/==><REMOVED_SECRET>/' > remplacements.txt
(cd ecommerce.git && git filter-repo --replace-text ../remplacements.txt)   # git-filter-repo 2.47.0 (PyPI, SHA-256 vérifié)

# 4. Vérifier AVANT de pousser, de deux façons indépendantes
#    a) Gitleaks sur toutes les références : 0 résultat attendu
#    b) recherche de Git lui-même, sans dépendre des règles : 0 commit attendu pour chaque valeur
while IFS= read -r v; do git -C ecommerce.git log --all --oneline -S"$v"; done < valeurs.txt | wc -l

# 5. Désactiver le ruleset, pousser les BRANCHES (refs/pull/* est en lecture seule sur GitHub), réactiver
gh api -X PUT repos/NourHareth/ecommerce/rulesets/28027598 -f enforcement=disabled
git -C ecommerce.git push --force https://github.com/NourHareth/ecommerce.git 'refs/heads/*:refs/heads/*'
gh api -X PUT repos/NourHareth/ecommerce/rulesets/28027598 -f enforcement=active
```

### Déroulement réel (2026-11-28)

| Mesure | Avant | Après |
|--------|-------|-------|
| Résultats Gitleaks, toutes références | 29 | **0** |
| Valeurs exposées distinctes | 6, dans 15 fichiers de l'historique | 0 commit qui les contient (`git log -S`) |
| Commits réécrits | — | 98, sur 9 branches |
| Ruleset désactivé | — | **44 s** (19:33:27Z → 19:34:11Z), inscrit en EXC-004 |
| Job *Secrets* (historique complet) | rouge | **vert** ([CI #46181859796](https://github.com/NourHareth/ecommerce/actions/runs/46181859796)), pipeline entièrement vert |

Preuve détaillée : `docs/evidence/2026-11-28-purge-historique.md`.

**Deux erreurs du premier essai**, corrigées avant tout push grâce à la vérification de l'étape 4 :
- **Le marqueur était lui-même détecté.** Le premier marqueur, le mot REMOVED_SECRET sans chevrons,
  ressemble à un mot de passe pour nos propres règles : placé dans une chaîne de connexion, il
  déclenchait encore 17 alertes. Il faut un marqueur que la configuration ignore.
- **Les valeurs imbriquées laissaient des restes.** Deux valeurs étaient le mot de passe suivi d'un
  caractère de ponctuation. Remplacées dans le mauvais ordre, elles laissaient le marqueur suivi de ce
  caractère, encore détecté (5 alertes). D'où le tri des valeurs, des plus longues aux plus courtes.

L'une des six valeurs était un **faux secret de démonstration** ajouté par erreur dans `docs/DEMO.md`.
La règle « ne jamais pousser de faux secret » s'applique aussi à la documentation : la démonstration
génère désormais sa valeur à l'exécution.

Après la purge :

| À faire | État |
|---------|------|
| **Réaligner chaque clone** sur la nouvelle histoire (`fetch --force`, branches remises sur `origin`, `reflog expire` + `gc`), ou le recloner. Ne jamais le fusionner avec l'ancienne histoire | poste de travail et VM `~/amcart` : faits, 0 commit contenant une valeur. `~/ecommerce`, ancien clone de l'équipe sur la VM : à recloner |
| **Mettre à jour les identifiants de commit** cités, grâce à la table `filter-repo/commit-map`. Les liens vers les exécutions de CI restent valides | 29 identifiants mis à jour |
| **Inscrire la désactivation du ruleset** au registre des exceptions | EXC-004 |
| **Relancer la CI** : le job *Secrets* doit passer au vert | fait |
| **Supprimer le dossier de travail** (valeurs, remplacements, rapports, sauvegarde) | fait |

## Ce que la purge ne garantit pas

- GitHub conserve les références des anciennes pull requests (`refs/pull/*`, 14 ici) et des vues en
  cache. Seul le support GitHub peut les supprimer.
- **Le dépôt amont garde les valeurs.** F5 existait déjà dans le projet d'origine
  (`saurabhnagp/ecommerce`, dont ce dépôt est un fork) : les valeurs y restent publiques, hors de notre
  contrôle.
- Les clones et forks existants, et les artefacts déjà produits (images ECR, caches de CI), gardent
  les anciennes valeurs.

C'est pourquoi l'**étape 1 est la seule réellement protectrice** : après rotation, une valeur restée
visible quelque part est inutile.
