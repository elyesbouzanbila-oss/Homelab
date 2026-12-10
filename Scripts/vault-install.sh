#!/usr/bin/env bash
# Install HashiCorp Vault on the Debian host as a native systemd service (Tier 2).
# Run ON homelab-host with sudo. Safe to re-run.
#
#   sudo bash Scripts/vault-install.sh
#   sudo VAULT_VERSION=2.2.2 bash Scripts/vault-install.sh
#
# This script only installs the package and starts the unit. It never runs
# `vault operator init` and never prints a key: the init output is the only copy
# of the unseal shares, so it stays with the operator (Tier 2, 1.2).
set -euo pipefail

VAULT_VERSION="${VAULT_VERSION:-}"
CONFIG=/etc/vault.d/vault.hcl
KEYRING=/usr/share/keyrings/hashicorp-archive-keyring.gpg
LIST=/etc/apt/sources.list.d/hashicorp.list

die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

[[ ${EUID} -eq 0 ]] || die "Run this script with sudo."
# shellcheck disable=SC1091
. /etc/os-release
CODENAME="${VERSION_CODENAME:-}"
[[ -n "$CODENAME" ]] || die "Cannot read VERSION_CODENAME from /etc/os-release."

echo "==> HashiCorp apt repository (Debian $CODENAME)"
apt-get install -y --no-install-recommends curl gnupg ca-certificates >/dev/null
if [[ ! -s "$KEYRING" ]]; then
  curl -fsSL https://apt.releases.hashicorp.com/gpg | gpg --dearmor -o "$KEYRING"
  chmod 0644 "$KEYRING"
fi
printf 'deb [signed-by=%s] https://apt.releases.hashicorp.com %s main\n' "$KEYRING" "$CODENAME" >"$LIST"

echo "==> Installing Vault"
apt-get update -q
if [[ -n "$VAULT_VERSION" ]]; then
  apt-get install -y "vault=$VAULT_VERSION"
else
  apt-get install -y vault
fi
vault version

if [[ ! -f "$CONFIG" ]]; then
  cat <<EOF

Vault is installed, but there is no configuration yet ($CONFIG is missing).
Write it from Tier 2, section 1.1, then come back. Nothing is running until then.

EOF
  exit 0
fi

echo "==> Starting the service"
# A sealed Vault still starts; the unit is only unhealthy when the config is wrong.
systemctl enable vault >/dev/null
systemctl restart vault
sleep 2
systemctl --no-pager --lines=0 status vault || true

cat <<'EOF'

Next steps (Tier 2):
  1. curl -sk https://192.168.1.124:8200/v1/sys/health    # sealed:true, initialized:false
  2. vault operator init                                  # by hand: it prints the shares
  3. bash Scripts/vault-unseal.sh                          # or unseal by hand
  4. bash Scripts/vault-k8s-setup.sh                       # KV engine, policy, k8s auth

Store the unseal shares outside this repository.
EOF
