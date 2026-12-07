#!/usr/bin/env bash
# Vault + Kubernetes auth setup for test-app (dev/prod). Safe to re-run.
# Needs: VAULT_ADDR, VAULT_CACERT, KUBECONFIG set; Vault unsealed; vault logged in.
set -euo pipefail

vault status >/dev/null || { echo "Vault unreachable or sealed"; exit 1; }
vault token lookup >/dev/null || { echo "Run 'vault login' first"; exit 1; }
kubectl get nodes >/dev/null || { echo "kubectl cannot reach the cluster"; exit 1; }

echo "== KV v2 engine and test secrets"
vault secrets list | grep -q '^secret/' || vault secrets enable -path=secret kv-v2
vault kv put secret/test-app/dev/db  username="dev-user"  password="dev-pass-123"  >/dev/null
vault kv put secret/test-app/prod/db username="prod-user" password="prod-pass-456" >/dev/null

echo "== Kubernetes auth method"
vault auth list | grep -q '^kubernetes/' || vault auth enable kubernetes

echo "== Service account Vault uses to validate logins"
kubectl -n kube-system get sa vault-auth >/dev/null 2>&1 || kubectl create serviceaccount vault-auth -n kube-system
kubectl get clusterrolebinding vault-auth-binding >/dev/null 2>&1 || \
  kubectl create clusterrolebinding vault-auth-binding \
    --clusterrole=system:auth-delegator --serviceaccount=kube-system:vault-auth
kubectl apply -f - <<'EOF'
apiVersion: v1
kind: Secret
metadata:
  name: vault-auth-token
  namespace: kube-system
  annotations:
    kubernetes.io/service-account.name: vault-auth
type: kubernetes.io/service-account-token
EOF

# The token controller fills in the token asynchronously
for i in $(seq 1 20); do
  TOKEN_B64=$(kubectl -n kube-system get secret vault-auth-token -o jsonpath='{.data.token}')
  [ -n "$TOKEN_B64" ] && break
  sleep 1
done
[ -n "$TOKEN_B64" ] || { echo "Token not generated"; exit 1; }
VAULT_SA_TOKEN=$(printf '%s' "$TOKEN_B64" | base64 -d)

kubectl config view --raw --minify --flatten \
  -o jsonpath='{.clusters[0].cluster.certificate-authority-data}' | base64 -d > "$HOME/k3s-ca.crt"

vault write auth/kubernetes/config \
  token_reviewer_jwt="$VAULT_SA_TOKEN" \
  kubernetes_host="https://192.168.1.101:6443" \
  kubernetes_ca_cert=@"$HOME/k3s-ca.crt"

echo "== Policies and roles (dev cannot read prod)"
vault policy write test-app-dev  - <<'EOF'
path "secret/data/test-app/dev/*" { capabilities = ["read"] }
EOF
vault policy write test-app-prod - <<'EOF'
path "secret/data/test-app/prod/*" { capabilities = ["read"] }
EOF

vault write auth/kubernetes/role/test-app-dev \
  bound_service_account_names=eso-vault bound_service_account_namespaces=development \
  policies=test-app-dev ttl=1h
vault write auth/kubernetes/role/test-app-prod \
  bound_service_account_names=eso-vault bound_service_account_namespaces=production \
  policies=test-app-prod ttl=1h

echo "== Done"
vault kv get secret/test-app/dev/db
vault auth list
