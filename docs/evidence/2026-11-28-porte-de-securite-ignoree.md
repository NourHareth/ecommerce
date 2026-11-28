# 2026-11-28 · La porte de sécurité « ignorée » comptait comme réussie

**Constat.** Dans GitHub Actions, un job dont une dépendance échoue est **ignoré** (*skipped*), et GitHub
compte un job ignoré comme un **succès** pour les contrôles requis. Notre job `Security gate` dépendait
de tous les contrôles : dès qu'un contrôle échouait, la porte était ignorée. Rendue obligatoire sur
`main`, elle aurait laissé fusionner la PR.

Deux exécutions réelles du même jour, avec les **mêmes trois contrôles en échec** (*Secrets* et
*Image user/product*, à cause de F5, pas encore purgée) :

| Exécution | Workflow | Contrôles en échec | Résultat de `Security gate` |
|-----------|----------|--------------------|-----------------------------|
| [CI #46163516367](https://github.com/NourHareth/ecommerce/actions/runs/46163516367) (PR #9) | version de `main` (avant correction) | Secrets, Image user-service, Image product-service | **skipped** : vu comme un succès par la protection de branche |
| [CI #46146779542](https://github.com/NourHareth/ecommerce/actions/runs/46146779542) (PR #8) | version corrigée | Secrets, Image user-service, Image product-service | **failure** : bloque la fusion |

**Correction (PR #8).** `security-gate` s'exécute toujours (`if: always()`) et vérifie lui-même le
résultat de chaque job. Le seul résultat non-`success` accepté est un DAST ignoré parce que le job
`plan` l'a décidé (push sur `main`, PR de documentation seule). Logique testée hors CI sur 7 cas,
voir la description de la PR #8.

**Leçon pour le rapport :** un contrôle de sécurité peut lui-même être faux. Celui-ci ne se voyait pas
tant que la porte n'était pas un check obligatoire. Il a fallu raisonner sur la sémantique de
l'outil, et non sur la couleur affichée.
