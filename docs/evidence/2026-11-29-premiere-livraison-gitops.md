# 2026-11-29 · Première livraison continue (GitOps) de bout en bout

- **Commit livré :** `02ae9d1` (fusion de la PR #16 sur `main`).
- **Environnements :** CI GitHub Actions, puis VM minikube `amcart`.
- **Commandes de vérification :** `gh run view`, `kubectl get` (application Argo CD, pods, images),
  `deploy/scripts/verify-hardening.sh`.

## 1. Chaîne exécutée, sans intervention

[CI #46252862160](https://github.com/NourHareth/ecommerce/actions/runs/46252862160), déclenchée par le
push sur `main` : de 10:32:59 à 10:35:38 UTC (2 min 39 s).

| Étape | Résultat |
|-------|----------|
| 5 contrôles de sécurité, build et tests | succès |
| DAST | ignoré : pas de DAST sur `main`, il a tourné sur la PR |
| Security gate | succès |
| Release · publish ×3 : build unique, Trivy (seuils de la PR), push ghcr.io, signature cosign + `cosign verify` | succès |
| Release · promote : écriture des digests sur `deploy/vm` | succès, commit `f48d4d9` « deploy(vm): 02ae9d1 » |
| Argo CD (dans le cluster) : synchronisation automatique de `f48d4d9` | `Synced`, puis `Healthy` |

## 2. L'image qui tourne est celle qui a été scannée et signée

Les trois sources donnent le même digest pour chaque service :
1. le digest enregistré par le job *publish* ;
2. le digest écrit dans `deploy/vm` (`deploy/k8s/overlays/vm/kustomization.yaml`) ;
3. le digest de l'image en cours d'exécution dans le pod (`.status.containerStatuses[0].imageID`).

| Service | Digest |
|---------|--------|
| user-service | `sha256:47cb177cccfb33af3f96ab83f30b5dc9a38dd1b02458b5db2b4eb2c9edd50a9e` |
| product-service | `sha256:2f12def354b6389b33ba7e627f6fbeeb462a0cf3eeca38a5a0a7d0f8969bd8fe` |
| ui | `sha256:cf2e20635e4375942a064546d75ff3c5feded163e55620d9c6c67f67a1036b2f` |

**Avant :** les pods exécutaient `amcart/<service>:04e629b4ae3b`, construites sur la VM par
`deploy.sh`. La CI scannait une autre construction des mêmes sources, jamais ces images-là.

**Signature.** Pour chacune des trois images, le job a exécuté `cosign verify` juste après la
signature (sortie « signature verified for ghcr.io/nourhareth/amcart-…@sha256:… »). La vérification
impose l'émetteur OIDC `https://token.actions.githubusercontent.com` et l'identité
`https://github.com/NourHareth/ecommerce/.github/workflows/ci.yml@refs/heads/main`. Une image signée
depuis une autre branche ou un autre dépôt serait refusée. Les signatures sont publiques : elles sont
inscrites dans le journal de transparence Sigstore.

## 3. Le durcissement s'applique aussi aux pods livrés par Argo CD

`deploy/scripts/verify-hardening.sh` sur les nouveaux pods : **14 réussis, 0 échec**.
- Admission : PSA et Kyverno refusent les pods non durcis, et un pod durci est admis (contrôle positif).
- Segmentation : 6 flux réseau testés.
- Application : SPA, API produits et santé de user-service répondent.

## 4. L'état réel suit Git (`selfHeal`)

`kubectl scale deploy/ui --replicas=3` (Git indique 1). Argo CD a remis `replicas=1` **en 2 s**
(opération `automated`), puis l'application est revenue à `Synced / Healthy`.

## 5. Ce que la première exécution a révélé

Un pipeline vert en PR ne prouve pas que la livraison fonctionne. Les jobs de release ne tournent que
sur `main`, et cinq problèmes ne sont apparus qu'à leur première exécution réelle :

| # | Symptôme | Cause | Correction |
|---|----------|-------|------------|
| 1 | Jobs de release ignorés sur `main` | condition implicite `success()`, fausse dès qu'un job en amont est ignoré (DAST) | conditions explicites `!cancelled() && …` (PR #15) |
| 2 | Échec de l'installation de cosign | l'étiquette `sigstore/cosign-installer@v4` n'existe pas | version épinglée `v4.1.3` (PR #15) |
| 3 | `denied` au push vers ghcr.io | GHCR a refusé le `GITHUB_TOKEN` de ce dépôt (un fork), malgré `packages: write` | jeton dédié `write:packages`, à courte échéance, dans l'environnement `ghcr-publish` réservé à `main` (PR #16, EXC-005) |
| 4 | `ImagePullBackOff` (401) pour user-service et product-service | paquets GHCR créés **privés** | paquets rendus publics : le code l'est déjà, et l'analyse de secrets bloquante de Trivy n'a rien trouvé dans les images |
| 5 | Boutique injoignable depuis le poste après la livraison | le `kubectl port-forward` de démonstration restait attaché à l'ancien pod `ui` | relancé. Ce n'est pas un défaut du pipeline : un `port-forward` vise un pod, pas le service |

**Échec sans interruption (n° 4).** Pendant le refus des images, Kubernetes a gardé les anciens pods
en service : la mise à jour progressive ne retire un pod qu'une fois son remplaçant prêt. La boutique
a continué de répondre. Une livraison ratée n'a donc pas coupé le service.
