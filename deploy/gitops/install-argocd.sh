#!/usr/bin/env bash
# Installs Argo CD and the AmCart application (continuous delivery, GitOps pull model).
#
#   deploy/gitops/install-argocd.sh          # after deploy/scripts/deploy.sh (secrets) and Kyverno
#
# - Argo CD version pinned; the official manifest is checked against its SHA-256 before use.
# - Namespace under Pod Security "restricted"; Dex (SSO) not used, scaled to 0: admin account only,
#   UI reached through `kubectl port-forward` (never exposed).
# - Repository polled every 60 s: the cluster is on a private network, GitHub cannot call a webhook.
set -euo pipefail

VERSION="v3.5.9"
SHA256="19521b3ccc2591fc86d89b18b47285d08ab397494b6b75199dad5cf231ff6b51"
URL="https://raw.githubusercontent.com/argoproj/argo-cd/$VERSION/manifests/install.yaml"
CONTEXT="${CONTEXT:-amcart}"
HERE="$(cd "$(dirname "$0")" && pwd)"
kubectl config use-context "$CONTEXT" >/dev/null

echo "==> Argo CD $VERSION (manifest SHA-256 checked)"
tmp="$(mktemp)"; trap 'rm -f "$tmp"' EXIT
curl -fsSL --retry 3 -o "$tmp" "$URL"
echo "$SHA256  $tmp" | sha256sum -c - >/dev/null && echo "    manifest checksum OK"

kubectl apply -f "$HERE/namespace.yaml"
kubectl -n argocd apply --server-side --force-conflicts -f "$tmp" >/dev/null
kubectl -n argocd scale deploy/argocd-dex-server --replicas=0
kubectl -n argocd patch configmap argocd-cm --type merge -p '{"data":{"timeout.reconciliation":"60s"}}'

echo "==> Waiting for Argo CD"
for d in argocd-server argocd-repo-server argocd-redis argocd-applicationset-controller argocd-notifications-controller; do
  kubectl -n argocd rollout status "deploy/$d" --timeout=600s
done
kubectl -n argocd rollout status statefulset/argocd-application-controller --timeout=600s
kubectl -n argocd rollout restart deploy/argocd-repo-server statefulset/argocd-application-controller >/dev/null   # pick up the 60 s polling

echo "==> AmCart project (least privilege) and application"
kubectl apply -f "$HERE/project.yaml" -f "$HERE/application.yaml"

echo
echo "Argo CD UI:  kubectl -n argocd port-forward svc/argocd-server 8443:443   -> https://127.0.0.1:8443"
echo "User admin, initial password (change it, then delete the secret):"
echo "  kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -d"
