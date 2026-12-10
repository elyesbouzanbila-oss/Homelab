#!/usr/bin/env bash
# Prepare vm-gpu and join it to k3s (Tier 4, sections 4.2-4.3).
# Run INSIDE vm-gpu with sudo. The NVIDIA driver must already be installed.
#
#   sudo K3S_URL=https://192.168.1.101:6443 bash gpu-node-setup.sh
#
# The k3s node token is read from stdin, never printed and never written to disk
# here. Get it on vm-control: sudo cat /var/lib/rancher/k3s/server/node-token
set -euo pipefail

K3S_URL="${K3S_URL:-https://192.168.1.101:6443}"
K3S_VERSION="${K3S_VERSION:-}"
KEYRING=/usr/share/keyrings/nvidia-container-toolkit-keyring.gpg
LIST=/etc/apt/sources.list.d/nvidia-container-toolkit.list

die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
log() { printf '\n==> %s\n' "$*"; }

[[ ${EUID} -eq 0 ]] || die "Run this script with sudo."

log "Checking the GPU driver"
command -v nvidia-smi >/dev/null 2>&1 || die "nvidia-smi not found: install the NVIDIA driver first (Tier 4, 4.2)."
nvidia-smi --query-gpu=name,memory.total,driver_version --format=csv,noheader

log "NVIDIA container toolkit"
apt-get install -y --no-install-recommends curl ca-certificates >/dev/null
curl -fsSL https://nvidia.github.io/libnvidia-container/gpgkey \
  | gpg --dearmor -o "$KEYRING"
curl -fsSL "https://nvidia.github.io/libnvidia-container/stable/deb/nvidia-container-toolkit.list" \
  | sed "s#^deb #deb [signed-by=$KEYRING] #" >"$LIST"
apt-get update -q
apt-get install -y nvidia-container-toolkit
dpkg-query -W -f='nvidia-container-toolkit ${Version}\n' nvidia-container-toolkit

log "Joining k3s"
if systemctl is-active --quiet k3s-agent; then
  echo "k3s-agent is already running; restarting it so it finds the toolkit."
  systemctl restart k3s-agent
else
  printf 'k3s node token: '
  read -rsp '' K3S_TOKEN
  echo
  [[ -n "$K3S_TOKEN" ]] || die "Empty token."
  export K3S_URL K3S_TOKEN
  installer=$(mktemp)
  trap 'rm -f "$installer"' EXIT
  curl -sfL https://get.k3s.io -o "$installer"
  if [[ -n "$K3S_VERSION" ]]; then
    INSTALL_K3S_VERSION="$K3S_VERSION" sh "$installer"
  else
    sh "$installer"
  fi
  unset K3S_TOKEN
  systemctl enable --now k3s-agent
fi

log "Verifying the nvidia runtime in containerd"
if grep -q 'nvidia' /var/lib/rancher/k3s/agent/etc/containerd/config.toml 2>/dev/null; then
  echo "containerd config mentions the nvidia runtime."
else
  echo "No nvidia runtime in the containerd config yet."
  echo "Restart the agent once more (systemctl restart k3s-agent) and check again."
fi

cat <<'EOF'

Node side is done. Now, on vm-control (kubectl):
  kubectl label node vm-gpu gpu=nvidia --overwrite
  kubectl taint node vm-gpu nvidia.com/gpu=present:NoSchedule --overwrite
  bash Scripts/verify-tier4.sh      # from the workstation, read-only
EOF
