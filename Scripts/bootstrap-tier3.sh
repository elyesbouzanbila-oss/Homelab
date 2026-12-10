#!/usr/bin/env bash
# Install the Tier 3 mesh pieces and mesh the demo namespaces.
# Run from the admin workstation (the laptop), not from a cluster VM:
# kubectl, the cluster kubeconfig and the linkerd CLI must be on PATH.
#
#   bash Scripts/bootstrap-tier3.sh
#   NAMESPACES="development demo" bash Scripts/bootstrap-tier3.sh
#
# Idempotent: every step is an apply. It does not install Flagger or the
# load tester: those come from `argocd/` through ArgoCD (Tier 3, phase 7).
# `production` is deliberately left unmeshed.
set -euo pipefail

NAMESPACES="${NAMESPACES:-development demo split}"
LINKERD_CHECK_ATTEMPTS="${LINKERD_CHECK_ATTEMPTS:-30}"

die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
log() { printf '\n==> %s\n' "$*"; }

for command_name in kubectl linkerd; do
  command -v "$command_name" >/dev/null 2>&1 || die "Required command not found: $command_name"
done
kubectl get nodes >/dev/null 2>&1 || die "kubectl cannot reach the cluster (check KUBECONFIG)."

log "Pre-flight"
linkerd check --pre || die "Pre-flight failed; fix it before installing (Tier 3, phase 1)."

log "Linkerd CRDs and control plane"
linkerd install --crds | kubectl apply -f -
linkerd install | kubectl apply -f -

log "Waiting for the control plane"
attempt=0
until linkerd check >/dev/null 2>&1; do
  attempt=$((attempt + 1))
  ((attempt < LINKERD_CHECK_ATTEMPTS)) || { linkerd check; die "linkerd check did not pass."; }
  sleep 5
done
linkerd check

log "Linkerd Viz"
linkerd viz install | kubectl apply -f -
attempt=0
until linkerd viz check >/dev/null 2>&1; do
  attempt=$((attempt + 1))
  ((attempt < LINKERD_CHECK_ATTEMPTS)) || { linkerd viz check; die "linkerd viz check did not pass."; }
  sleep 5
done
linkerd viz check

log "Meshing: $NAMESPACES"
for ns in $NAMESPACES; do
  if ! kubectl get namespace "$ns" >/dev/null 2>&1; then
    echo "Skipping $ns: namespace does not exist yet."
    continue
  fi
  kubectl annotate namespace "$ns" linkerd.io/inject=enabled --overwrite >/dev/null
  # Injection happens at pod creation, so the annotation needs a restart.
  kubectl -n "$ns" rollout restart deployment >/dev/null 2>&1 || true
done

for ns in $NAMESPACES; do
  kubectl get namespace "$ns" >/dev/null 2>&1 || continue
  echo
  echo "--- $ns"
  kubectl -n "$ns" get pods
done

cat <<'EOF'

Next steps (Tier 3):
  - The mesh add-ons (linkerd-smi, flagger, flagger-loadtester) and the demo app
    are Applications in argocd/; ArgoCD installs them after a commit and push.
  - Verify with: bash Scripts/verify-tier3.sh
  - A canary only moves if traffic hits the canary pods; the Flagger load-test
    webhook does that, and the load tester must itself be meshed (2/2).
EOF
