#!/usr/bin/env bash
# Vault + Kubernetes auth setup for Open WebUI (Tier 4 Phase 10).
# Run from the admin workstation. Needs: kubectl, the cluster kubeconfig,
# VAULT_ADDR and VAULT_CACERT set. Vault must be unsealed and the user must
# be logged in:  vault login
#
#   export VAULT_ADDR=https://192.168.1.124:8200
#   export VAULT_CACERT=$HOME/vault-ca.crt
#   bash Scripts/vault-ai-setup.sh
#
# Safe to re-run. It never prints a secret value: it checks only that key
# names exist. The secret itself is set by hand and is never in Git:
#
#   openssl rand -hex 32 | vault kv put secret/ai/webui secret_key=-
#   (from the login shell; sudo strips VAULT_ADDR/VAULT_CACERT and the login)
set -euo pipefail

VAULT_ADDR="${VAULT_ADDR:-https://192.168.1.124:8200}"
export VAULT_ADDR

die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

command -v vault >/dev/null 2>&1 || die "vault CLI not found in PATH."
command -v kubectl >/dev/null 2>&1 || die "kubectl not found in PATH."
kubectl get nodes >/dev/null 2>&1 || die "kubectl cannot reach the cluster."

if ! vault status 2>&1 | grep -qE '^Sealed[[:space:]]+false'; then
  cat >&2 <<EOF
Vault is not answering unsealed at $VAULT_ADDR.
Set VAULT_ADDR and VAULT_CACERT first: the cert is valid for
192.168.1.124, not for 127.0.0.1. Run the login shell, not sudo.
EOF
  exit 1
fi
vault token lookup >/dev/null 2>&1 || die "Run 'vault login' first (sudo loses the login)."

# The namespace and the service account come from Git (argocd/ai.yaml).
kubectl -n ai get namespace >/dev/null 2>&1 || die "Namespace ai does not exist yet; sync the ai app first."

echo "== Policy: ai-webui reads only secret/data/ai/webui =="
vault policy write ai-webui - >/dev/null <<'EOF'
path "secret/data/ai/webui" { capabilities = ["read"] }
path "secret/metadata/ai/webui" { capabilities = ["read", "list"] }
EOF

echo "== Role: ai-webui bound to eso-vault in ai =="
vault write auth/kubernetes/role/ai-webui \
  bound_service_account_names=eso-vault \
  bound_service_account_namespaces=ai \
  policies=ai-webui ttl=1h >/dev/null

if vault kv metadata get secret/ai/webui >/dev/null 2>&1; then
  echo "Secret secret/ai/webui exists."
else
  cat <<'EOF'

The secret itself is not there yet. Create it by hand (no sudo):
  openssl rand -hex 32 | vault kv put secret/ai/webui secret_key=-
EOF
fi

cat <<'EOF'

Done. Next: commit the stacks/ai/ manifests and let ArgoCD sync.
Verify: kubectl -n ai get secretstore,externalsecret,secret open-webui-secret
EOF
