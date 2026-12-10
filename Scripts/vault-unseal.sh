#!/usr/bin/env bash
# Unseal Vault after a reboot (Tier 2, used again in Tiers 3 and 4).
# Run on the host. Prompts for the shares; nothing is written to disk, history or
# the environment, and no share is echoed.
#
#   export VAULT_ADDR=https://192.168.1.124:8200
#   export VAULT_CACERT=/path/to/vault-ca.crt      # the cert SAN is the host IP
#   bash Scripts/vault-unseal.sh
#
# SHARES=3 by default; the lab uses a 3-of-5 Shamir split.
set -euo pipefail

VAULT_ADDR="${VAULT_ADDR:-https://192.168.1.124:8200}"
SHARES="${SHARES:-3}"
export VAULT_ADDR

die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

command -v vault >/dev/null 2>&1 || die "vault CLI not found in PATH."
[[ "$SHARES" =~ ^[0-9]+$ ]] || die "SHARES must be a number."

is_sealed() { vault status 2>/dev/null | grep -qE '^Sealed[[:space:]]+true'; }

if ! vault status 2>&1 | grep -qE '^Sealed'; then
  cat >&2 <<EOF
Vault did not answer at $VAULT_ADDR.
Set VAULT_ADDR and VAULT_CACERT first: the cert is valid for the host IP
(192.168.1.124), not for 127.0.0.1, and the lab CA is not in the system store.
EOF
  exit 1
fi

if ! is_sealed; then
  echo "Vault is already unsealed."
  vault status
  exit 0
fi

for ((i = 1; i <= SHARES; i++)); do
  is_sealed || break
  printf 'Unseal share %d/%d: ' "$i" "$SHARES"
  read -rsp '' share
  echo
  [[ -n "$share" ]] || die "Empty share; stopping."
  vault operator unseal "$share" >/dev/null || die "Vault rejected that share."
  unset share
done

if is_sealed; then
  die "Still sealed after $SHARES shares; the split may need more shares."
fi

echo
vault status
cat <<'EOF'

Unsealed. ESO recovers on its own within its refresh interval (1m) and the
ArgoCD apps that were Degraded because of a sealed Vault go Healthy without a
sync. Check: kubectl -n argocd get applications
EOF
