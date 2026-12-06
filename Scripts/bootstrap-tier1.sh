#!/usr/bin/env bash
# Bootstrap Tier 1 from the admin workstation (WSL/Linux), not from a cluster VM.
#
# Prerequisites:
#   - The three VMs and their ufw rules are configured as described in Tier 1.
#   - Key-based SSH and passwordless sudo work on all three VMs.
#   - kubectl is installed locally; the GitOps manifests are committed and pushed.
#
# Usage:
#   bash Scripts/bootstrap-tier1.sh
#   SSH_USER=chief KUBECONFIG_FILE="$HOME/.kube/homelab.yaml" bash Scripts/bootstrap-tier1.sh
#
# Optional overrides: K3S_VERSION, ARGOCD_MANIFEST_URL, ARGOCD_TIMEOUT.
# The kubeconfig is written outside this repository. The k3s node token is passed
# over SSH stdin and is never printed or stored by this script in a temporary file.
set -euo pipefail
{ set +x; } 2>/dev/null  # Do not expose the node token if this script is run with bash -x.

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd -- "$SCRIPT_DIR/.." && pwd)"

SSH_USER="${SSH_USER:-chief}"
CONTROL_PLANE_IP="192.168.1.101"
K3S_VERSION="${K3S_VERSION:-v1.37.3+k3s1}"
KUBECONFIG_FILE="${KUBECONFIG_FILE:-$HOME/.kube/homelab.yaml}"
ARGOCD_MANIFEST_URL="${ARGOCD_MANIFEST_URL:-https://raw.githubusercontent.com/argoproj/argo-cd/stable/manifests/install.yaml}"
ARGOCD_TIMEOUT="${ARGOCD_TIMEOUT:-600s}"
ROOT_APPLICATION="$REPO_ROOT/argocd/root.yaml"

SSH_OPTIONS=(-o BatchMode=yes -o ConnectTimeout=10)
control="$SSH_USER@$CONTROL_PLANE_IP"
worker_names=(vm-worker-1 vm-worker-2)
worker_targets=("$SSH_USER@192.168.1.102" "$SSH_USER@192.168.1.103")

log() {
  printf '\n==> %s\n' "$*"
}

die() {
  printf 'ERROR: %s\n' "$*" >&2
  exit 1
}

ssh_node() {
  local target="$1"
  shift
  ssh "${SSH_OPTIONS[@]}" "$target" "$@"
}

wait_until() {
  local description="$1"
  local attempts="$2"
  local interval="$3"
  shift 3

  local attempt
  for ((attempt = 1; attempt <= attempts; attempt++)); do
    if "$@" >/dev/null 2>&1; then
      printf '%s is ready.\n' "$description"
      return 0
    fi
    sleep "$interval"
  done

  printf 'ERROR: Timed out waiting for %s.\n' "$description" >&2
  return 1
}

[[ "$SSH_USER" =~ ^[A-Za-z_][A-Za-z0-9_-]*$ ]] || die "Invalid SSH_USER."
[[ "$K3S_VERSION" =~ ^[A-Za-z0-9._+-]+$ ]] || die "Invalid K3S_VERSION."
[[ -f "$ROOT_APPLICATION" ]] || die "Missing $ROOT_APPLICATION."

for command_name in ssh kubectl sed grep mktemp; do
  command -v "$command_name" >/dev/null 2>&1 || die "Required command not found: $command_name"
done

log "Checking SSH and sudo on all three nodes"
for target in "$control" "${worker_targets[@]}"; do
  printf 'Checking %s...\n' "$target"
  ssh_node "$target" 'sudo -n true' || die "SSH or passwordless sudo failed for $target"
done

log "Ensuring the k3s server is installed on vm-control"
if ssh_node "$control" 'sudo systemctl is-active --quiet k3s'; then
  echo "k3s server is already running; skipping installation."
else
  # k3s can restart networking and make SSH return 255; readiness is checked below.
  set +e
  ssh_node "$control" "
    set -e
    installer=\$(mktemp)
    trap 'rm -f \"\$installer\"' EXIT
    curl -sfL https://get.k3s.io -o \"\$installer\"
    sudo env 'INSTALL_K3S_VERSION=$K3S_VERSION' sh \"\$installer\"
  "
  install_status=$?
  set -e
  if ((install_status != 0 && install_status != 255)); then
    die "The k3s server installer failed with status $install_status."
  fi
fi
wait_until "k3s server API" 60 5 \
  ssh_node "$control" 'sudo k3s kubectl get --raw=/readyz'

node_token=""
for index in "${!worker_targets[@]}"; do
  name="${worker_names[$index]}"
  target="${worker_targets[$index]}"
  log "Ensuring k3s-agent is installed on $name"

  if ssh_node "$target" 'sudo systemctl is-active --quiet k3s-agent'; then
    echo "k3s-agent is already running; skipping installation."
    continue
  fi

  if [[ -z "$node_token" ]]; then
    node_token="$(ssh_node "$control" 'sudo cat /var/lib/rancher/k3s/server/node-token')"
    [[ "$node_token" == *::server:* ]] || die "Could not read a valid k3s server token."
  fi

  set +e
  printf '%s\n' "$node_token" | ssh_node "$target" "
    set -e
    IFS= read -r K3S_TOKEN
    export K3S_TOKEN
    export K3S_URL='https://$CONTROL_PLANE_IP:6443'
    export INSTALL_K3S_VERSION='$K3S_VERSION'
    installer=\$(mktemp)
    trap 'rm -f \"\$installer\"' EXIT
    curl -sfL https://get.k3s.io -o \"\$installer\"
    sudo --preserve-env=K3S_URL,K3S_TOKEN,INSTALL_K3S_VERSION sh \"\$installer\"
  "
  install_status=$?
  set -e
  if ((install_status != 0 && install_status != 255)); then
    die "The k3s-agent installer on $name failed with status $install_status."
  fi

  wait_until "k3s-agent on $name" 60 5 \
    ssh_node "$target" 'sudo systemctl is-active --quiet k3s-agent'
done
unset node_token

log "Waiting for all three nodes to become Ready"
wait_until "all three nodes" 60 5 \
  ssh_node "$control" \
    'sudo k3s kubectl wait --for=condition=Ready node/vm-control node/vm-worker-1 node/vm-worker-2 --timeout=5s'

log "Writing the laptop kubeconfig to $KUBECONFIG_FILE"
mkdir -p "$(dirname -- "$KUBECONFIG_FILE")"
kubeconfig_tmp="$(mktemp)"
trap 'rm -f -- "$kubeconfig_tmp"' EXIT
ssh_node "$control" 'sudo cat /etc/rancher/k3s/k3s.yaml' \
  | sed "s|https://127.0.0.1:6443|https://$CONTROL_PLANE_IP:6443|" >"$kubeconfig_tmp"
grep -q "server: https://$CONTROL_PLANE_IP:6443" "$kubeconfig_tmp" \
  || die "The downloaded kubeconfig did not contain the expected server address."
mv "$kubeconfig_tmp" "$KUBECONFIG_FILE"
chmod 600 "$KUBECONFIG_FILE"
trap - EXIT
export KUBECONFIG="$KUBECONFIG_FILE"
kubectl get nodes -o wide

log "Installing or updating ArgoCD"
printf '%s\n' \
  'apiVersion: v1' \
  'kind: Namespace' \
  'metadata:' \
  '  name: argocd' \
  | kubectl apply -f -
kubectl apply -n argocd --server-side --force-conflicts -f "$ARGOCD_MANIFEST_URL"
kubectl wait --for=condition=Established crd/applications.argoproj.io --timeout=120s
kubectl wait --for=condition=Available deployments --all -n argocd --timeout="$ARGOCD_TIMEOUT"
kubectl wait --for=condition=Ready pods --all -n argocd --timeout="$ARGOCD_TIMEOUT"

log "Applying the root ArgoCD Application"
kubectl apply -f "$ROOT_APPLICATION"
kubectl get applications -n argocd

cat <<EOF

Tier 1 bootstrap complete. ArgoCD will sync the child Applications from Git.
Follow progress with:
  KUBECONFIG="$KUBECONFIG_FILE" kubectl get applications -n argocd
EOF
