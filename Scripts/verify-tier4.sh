#!/usr/bin/env bash
# Read-only Tier 4 verification. Run from the admin workstation.
# Nothing is created or changed; the exit code is 1 if an essential check fails.
#
#   bash Scripts/verify-tier4.sh
#   GPU_NODE=vm-gpu AI_NS=ai bash Scripts/verify-tier4.sh
set -uo pipefail

GPU_NODE="${GPU_NODE:-vm-gpu}"
AI_NS="${AI_NS:-ai}"
FAIL=0
step() { printf '\n==> %s\n' "$*"; }
fail() { FAIL=1; printf 'FAIL: %s\n' "$*"; }

command -v kubectl >/dev/null 2>&1 || { echo "kubectl not found" >&2; exit 1; }
kubectl get nodes >/dev/null 2>&1 || { echo "kubectl cannot reach the cluster" >&2; exit 1; }

step "Node $GPU_NODE"
if kubectl get node "$GPU_NODE" >/dev/null 2>&1; then
  kubectl get node "$GPU_NODE" -o custom-columns=NAME:.metadata.name,STATUS:.status.conditions[-1].type,GPU_LABEL:.metadata.labels.gpu
  gpu_count=$(kubectl get node "$GPU_NODE" -o jsonpath='{.status.allocatable.nvidia\.com/gpu}')
  echo "allocatable nvidia.com/gpu: ${gpu_count:-<none>}"
  [[ "${gpu_count:-0}" == "1" ]] || fail "the node does not advertise one GPU"
else
  fail "node $GPU_NODE does not exist"
fi

step "NVIDIA device plugin"
kubectl -n nvidia-device-plugin get pods -o wide || fail "device plugin namespace missing"

step "RuntimeClasses"
kubectl get runtimeclass || fail "cannot list RuntimeClasses"

step "ArgoCD applications"
kubectl -n argocd get applications 2>/dev/null | grep -E 'NAME|gpu-runtimeclass|nvidia-device-plugin|ai' \
  || fail "cannot read the Applications (expected gpu-runtimeclass, nvidia-device-plugin, ai)"

step "Pods in $AI_NS"
if kubectl -n "$AI_NS" get pods -o wide 2>/dev/null; then
  kubectl -n "$AI_NS" get pods -o wide --no-headers | while read -r name ready status rest; do
    [[ "$ready" == "1/1" ]] || echo "not ready: $name ($status)"
  done
  placement=$(kubectl -n "$AI_NS" get pods -l app=ollama -o jsonpath='{.items[*].spec.nodeName}')
  echo "ollama runs on: ${placement:-<not scheduled>}"
  [[ "$placement" == "$GPU_NODE" ]] || fail "ollama is not on $GPU_NODE (it would run on CPU)"
else
  fail "namespace $AI_NS has no pods"
fi

step "Models on the PVC"
kubectl -n "$AI_NS" exec deploy/ollama -- ollama list 2>/dev/null \
  || fail "cannot list models (pod not ready?)"

step "Ingress for the UI"
kubectl -n "$AI_NS" get ingress 2>/dev/null || fail "no Ingress in $AI_NS"

step "Windows hosts entry"
if command -v grep >/dev/null 2>&1 && [[ -r /c/Windows/System32/drivers/etc/hosts ]]; then
  if grep -qw 'ai.local' /c/Windows/System32/drivers/etc/hosts; then
    echo "ai.local is in the Windows hosts file."
  else
    fail "ai.local is missing from the Windows hosts file (browser shows Server Not Found)"
  fi
else
  echo "Not on the Windows laptop; check the hosts file by hand."
fi

if ((FAIL)); then
  echo
  echo "One or more checks failed; see the lines marked FAIL."
  exit 1
fi
echo
echo "All Tier 4 checks passed."
