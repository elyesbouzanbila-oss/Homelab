#!/usr/bin/env bash
# Read-only Tier 3 verification. Run from the admin workstation.
# Nothing is created or changed; the exit code is 1 if an essential check fails.
#
#   bash Scripts/verify-tier3.sh
set -uo pipefail

FAIL=0
step() { printf '\n==> %s\n' "$*"; }
fail() { FAIL=1; printf 'FAIL: %s\n' "$*"; }

command -v kubectl >/dev/null 2>&1 || { echo "kubectl not found" >&2; exit 1; }
command -v linkerd >/dev/null 2>&1 || { echo "linkerd CLI not found" >&2; exit 1; }
kubectl get nodes >/dev/null 2>&1 || { echo "kubectl cannot reach the cluster" >&2; exit 1; }

step "Linkerd control plane"
linkerd check || fail "linkerd check"

step "Linkerd Viz"
linkerd viz check || fail "linkerd viz check"

step "Injection per namespace"
for ns in development demo split production; do
  kubectl get namespace "$ns" >/dev/null 2>&1 || { printf '%-12s %s\n' "$ns" "(absent)"; continue; }
  printf '%-12s %s\n' "$ns" "$(kubectl get namespace "$ns" -o jsonpath='{.metadata.annotations.linkerd\.io/inject}' 2>/dev/null)"
done

step "Sidecar count (one line per injected pod)"
kubectl get pods -A -o jsonpath='{range .items[*]}{.metadata.namespace}/{.metadata.name}{"\t"}{range .status.containerStatuses[*]}{.name}{" "}{end}{"\n"}{end}' \
  | grep -c 'linkerd-proxy' | sed 's/^/pods with a linkerd-proxy: /'

step "mTLS on development"
linkerd viz edges deploy -n development || fail "linkerd viz edges"

step "Traffic per workload, development"
linkerd viz stat deploy -n development || fail "linkerd viz stat"

step "Flagger canary in demo"
if kubectl -n demo get canary >/dev/null 2>&1; then
  kubectl -n demo get canary
  kubectl -n demo get deploy
else
  echo "No Canary in demo (the podinfo Application is not synced yet)."
fi

if ((FAIL)); then
  echo
  echo "One or more checks failed; see the lines marked FAIL."
  exit 1
fi
echo
echo "All Tier 3 checks passed."
