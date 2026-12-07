# Tier 2 Project: Secrets Management with Vault + External Secrets Operator

> **Goal:** Add a proper secrets layer to your k3s cluster. Store secrets in HashiCorp Vault and sync them into Kubernetes with External Secrets Operator (ESO).
> **What it proves:** Security mindset, secret lifecycle management, Kubernetes integration, least privilege.
> **Time estimate:** 2–4 weeks.
> **Prerequisite:** Tier 1 cluster running (or any working Kubernetes cluster), with ArgoCD and a Git repo from Tier 1.

---

## 1. Overview

### What you're building

A HashiCorp Vault instance running on the Debian host (outside the cluster), integrated with your k3s cluster via External Secrets Operator. Application secrets live in Vault, are synced into Kubernetes as native Secrets, and consumed by pods unchanged. No plaintext secrets in Git.

### Architecture

```
Debian host (192.168.1.124): Vault (KV v2, policies, auth backends, audit log)
     ▲
     │ HTTP in this lab (use TLS in production) / Kubernetes auth
     │
vm-control: External Secrets Operator
     │
     ├─ reads ExternalSecret CRDs
     └─ creates K8s Secrets → consumed by app pods
```

### Why this matters (interview talking point)

- Kubernetes Secrets are base64-encoded, not encrypted at rest by default.
- Storing secrets in Git (even Sealed Secrets) has tradeoffs.
- Vault provides centralised secret management, audit logging, rotation, and fine-grained access control.
- ESO bridges Vault and Kubernetes without changing application code.

---

## 2. Prerequisites

- [ ] Tier 1 k3s cluster running and accessible from laptop
- [ ] Debian host from Tier 0 (SSH access with sudo)
- [ ] `helm` and `kubectl` on laptop
- [ ] Basic understanding of Kubernetes Secrets and RBAC

### Install Vault CLI on laptop

```bash
# macOS
brew install hashicorp/tap/vault

# Linux
wget -O- https://apt.releases.hashicorp.com/gpg | sudo gpg --dearmor --yes -o /usr/share/keyrings/hashicorp-archive-keyring.gpg
echo "deb [arch=amd64 signed-by=/usr/share/keyrings/hashicorp-archive-keyring.gpg] https://apt.releases.hashicorp.com trixie main" | sudo tee /etc/apt/sources.list.d/hashicorp.list
sudo apt update
sudo apt install -y vault
```

---

## 3. Step-by-Step Build

### Phase 1: Deploy Vault on the host

**1.1 Install and configure Vault as a service on the host**

Vault runs as a normal systemd service on the Debian host, outside the cluster. It is **not** run in Docker: Docker on the same host as a libvirt bridge can break the VMs' networking (see Tier 0).

It also uses file storage instead of dev mode. Dev mode keeps everything in memory, so every restart wipes your secrets, policies and auth config and you'd redo Phase 2 each time. A real server takes a few more steps and teaches the init/unseal workflow, which is a real interview topic.

```bash
# On the Debian host
wget -O- https://apt.releases.hashicorp.com/gpg | sudo gpg --dearmor -o /usr/share/keyrings/hashicorp-archive-keyring.gpg
. /etc/os-release
echo "deb [signed-by=/usr/share/keyrings/hashicorp-archive-keyring.gpg] https://apt.releases.hashicorp.com $VERSION_CODENAME main" | sudo tee /etc/apt/sources.list.d/hashicorp.list
sudo apt update && sudo apt install -y vault
```

(If `apt update` says the repository doesn't list your Debian release yet, use the previous release's name, such as `bookworm`, in that line, or download the binary from releases.hashicorp.com.)

```bash
sudo mkdir -p /opt/vault/data /var/log/vault
sudo chown vault:vault /opt/vault/data /var/log/vault

sudo tee /etc/vault.d/vault.hcl > /dev/null <<'EOF'
ui            = true
disable_mlock = true

storage "file" {
  path = "/opt/vault/data"
}

listener "tcp" {
  address     = "0.0.0.0:8200"
  tls_disable = true
}

api_addr = "http://192.168.1.124:8200"
EOF

sudo systemctl enable --now vault
sudo systemctl status vault --no-pager | head -5
```

(`tls_disable = true` is a lab shortcut. See "Production Gaps". If Vault fails to start, read `journalctl -u vault`; the package may ship extra default settings that conflict with this file.)

**1.2 Initialise and unseal Vault**

```bash
# On laptop
export VAULT_ADDR=http://192.168.1.124:8200
vault status                       # shows Initialized: false, Sealed: true

vault operator init -key-shares=1 -key-threshold=1
# Prints one Unseal Key and an Initial Root Token.
# Save both in a password manager. Never put them in Git.

vault operator unseal              # paste the Unseal Key
vault login                        # paste the Initial Root Token
vault status                       # Sealed: false
```

One key share is a lab simplification. Production splits the unseal key across several people (for example 5 shares, threshold 3).

> **Important:** Vault starts **sealed** after every restart. Until you run `vault operator unseal` again, ESO can't read secrets and your ExternalSecrets will show errors. Existing Kubernetes Secrets keep working in the meantime, but they won't refresh.

**1.3 Enable KV v2 secrets engine**

```bash
vault secrets enable -path=secret kv-v2
```

**1.4 Store a test secret**

```bash
vault kv put secret/sample-app/db \
  username="appuser" \
  password="super-secret-password-123"

vault kv get secret/sample-app/db
```

(Typing a real password on the command line stores it in your shell history. That's fine for this fake value; for real secrets, prefix the command with a space if your shell ignores space-prefixed commands, or use the Vault UI.)

---

### Phase 2: Configure Vault Auth for Kubernetes

**2.1 Enable Kubernetes auth method**

```bash
vault auth enable kubernetes
```

**2.2 Configure Kubernetes auth**

Vault runs *outside* the cluster (on the Debian host), so it needs its own credential to ask the k3s API server "is this service account token valid?" (the TokenReview API). Get the cluster's CA cert and a long-lived service account token.

```bash
# On laptop: create a service account for Vault in the cluster
kubectl create serviceaccount vault-auth -n kube-system
kubectl create clusterrolebinding vault-auth-binding \
  --clusterrole=system:auth-delegator \
  --serviceaccount=kube-system:vault-auth

# Create a long-lived token for it (the approach HashiCorp documents
# for Vault running outside the cluster)
kubectl apply -f - <<EOF
apiVersion: v1
kind: Secret
metadata:
  name: vault-auth-token
  namespace: kube-system
  annotations:
    kubernetes.io/service-account.name: vault-auth
type: kubernetes.io/service-account-token
EOF

VAULT_SA_TOKEN=$(kubectl -n kube-system get secret vault-auth-token -o jsonpath='{.data.token}' | base64 -d)

# Get the CA cert
kubectl config view --raw --minify --flatten -o jsonpath='{.clusters[0].cluster.certificate-authority-data}' | base64 -d > /tmp/k3s-ca.crt
```

Why not `kubectl create token --duration=8760h`? Kubernetes can cap the lifetime it grants, and when a short-lived token expires Vault silently loses the ability to verify logins and authentication starts failing. The long-lived token Secret avoids that. The trade-off is a credential that doesn't expire, which is worth a line in your README (production would use JWT auth or run Vault in-cluster with short-lived tokens).

Configure Vault:

```bash
vault write auth/kubernetes/config \
  token_reviewer_jwt="$VAULT_SA_TOKEN" \
  kubernetes_host="https://192.168.1.101:6443" \
  kubernetes_ca_cert=@/tmp/k3s-ca.crt
```

**2.3 Create a Vault policy for the sample app**

```bash
vault policy write sample-app - <<EOF
path "secret/data/sample-app/*" {
  capabilities = ["read"]
}
EOF
```

**2.4 Create a Kubernetes auth role**

```bash
vault write auth/kubernetes/role/sample-app \
  bound_service_account_names=sample-app \
  bound_service_account_namespaces=default \
  policies=sample-app \
  ttl=1h
```

---

### Phase 3: Install External Secrets Operator (ESO)

**3.1 Install ESO via Helm**

```bash
helm repo add external-secrets https://charts.external-secrets.io
helm repo update

helm install external-secrets external-secrets/external-secrets \
  -n external-secrets \
  --create-namespace \
  --set installCRDs=true
```

**3.2 Verify**

```bash
kubectl get pods -n external-secrets
kubectl get crd | grep external-secrets
```

**3.3 Create a SecretStore (namespace-scoped)**

Use a namespaced `SecretStore` per app namespace, each logging in as that namespace's own service account and Vault role. A single shared `ClusterSecretStore` tied to one service account in `default` would give every namespace that same Vault access, which defeats least privilege.

```yaml
# secret-store.yaml
apiVersion: external-secrets.io/v1
kind: SecretStore
metadata:
  name: vault-backend
  namespace: default
spec:
  provider:
    vault:
      server: "http://192.168.1.124:8200"
      path: "secret"
      version: "v2"
      auth:
        kubernetes:
          mountPath: "kubernetes"
          role: "sample-app"
          serviceAccountRef:
            name: sample-app
```

(Older ESO chart versions use `apiVersion: external-secrets.io/v1beta1`. If `kubectl apply` says the version isn't served, run `kubectl get crd secretstores.external-secrets.io -o jsonpath='{.spec.versions[*].name}'` and use one of the listed versions.)

The service account `sample-app` must exist first (Phase 4.1), so create it now:

```bash
kubectl create serviceaccount sample-app
kubectl apply -f secret-store.yaml
kubectl get secretstore vault-backend
# STATUS should be Valid
```

---

### Phase 4: Migrate App Secrets to Vault + ESO

**4.1 Confirm the app's service account exists**

```bash
kubectl get serviceaccount sample-app   # created in Phase 3.3
```

**4.2 Create an ExternalSecret resource**

```yaml
# external-secret.yaml
apiVersion: external-secrets.io/v1
kind: ExternalSecret
metadata:
  name: sample-app-db
  namespace: default
spec:
  refreshInterval: 1m
  secretStoreRef:
    name: vault-backend
    kind: SecretStore
  target:
    name: sample-app-db    # name of the K8s Secret created
    creationPolicy: Owner
  data:
    - secretKey: username
      remoteRef:
        key: sample-app/db
        property: username
    - secretKey: password
      remoteRef:
        key: sample-app/db
        property: password
```

```bash
kubectl apply -f external-secret.yaml
```

**4.3 Verify the secret was created**

```bash
kubectl get externalsecret sample-app-db
# STATUS should be SecretSynced

kubectl get secret sample-app-db -o jsonpath='{.data.username}' | base64 -d; echo
kubectl get secret sample-app-db -o jsonpath='{.data.password}' | base64 -d; echo
```

(Decode one key at a time. `{.data}` returns a JSON map, which `base64 -d` can't decode.)

**4.4 Update the app deployment to use the secret**

```yaml
# In deployment.yaml, add env vars:
env:
  - name: DB_USERNAME
    valueFrom:
      secretKeyRef:
        name: sample-app-db
        key: username
  - name: DB_PASSWORD
    valueFrom:
      secretKeyRef:
        name: sample-app-db
        key: password
```

**4.5 Commit and push; ArgoCD syncs the new manifests**

Order matters: the `ExternalSecret` and `SecretStore` kinds only exist once ESO is installed. Install ESO first (Helm, or as its own ArgoCD Application) before ArgoCD tries to sync manifests that use those kinds. Otherwise the sync fails with "no matches for kind". Adding the sync option `SkipDryRunOnMissingResource=true` to the Application also helps.

---

### Phase 5: Secret Rotation Demo

**5.1 Update the secret in Vault**

```bash
vault kv patch secret/sample-app/db password="rotated-password-456"
vault kv get secret/sample-app/db   # note version went up; KV v2 keeps history
```

**5.2 Watch ESO refresh**

```bash
# ESO refreshes every 1m by default
kubectl get externalsecret sample-app-db -w
```

**5.3 Verify the K8s Secret updated**

```bash
kubectl get secret sample-app-db -o jsonpath='{.data.password}' | base64 -d
```

**5.4 Document restart behavior**

- ESO updates the K8s Secret, but pods don't auto-restart.
- Options: use a tool like `stakater/Reloader` to auto-restart pods on secret change, or accept manual rollout.
- Document this tradeoff in your README.

---

### Phase 6: Audit Logging

**6.1 Enable Vault audit log**

```bash
# Needs a privileged token (your root token in this lab)
vault audit enable file file_path=/var/log/vault/audit.log
```

**6.2 Generate some activity**

```bash
vault kv get secret/sample-app/db
```

**6.3 View audit log**

```bash
# On the host (the log is owned by the vault user)
sudo cat /var/log/vault/audit.log | jq .
```

Each entry shows: who (token accessor), what (path), when (timestamp), from where (remote address). Secret values in the log are HMAC-hashed rather than stored in plaintext, which is worth mentioning in an interview.

---

### Phase 7: GitOps Integration

Put all Vault-related K8s manifests (SecretStore, ExternalSecret, RBAC) into your GitOps repo. ArgoCD manages them alongside app manifests.

```
homelab-gitops/
├── apps/
│   └── sample-app/
│       ├── deployment.yaml
│       ├── service.yaml
│       ├── ingress.yaml
│       └── external-secret.yaml    # new
├── infra/
│   └── vault/
│       ├── secret-store.yaml
│       └── rbac.yaml    # service account(s) used by ESO to log in to Vault
└── argocd/
    ├── sample-app.yaml
    └── vault-infra.yaml
```

---

## 4. Troubleshooting

| Problem | Solution |
|---|---|
| ESO can't connect to Vault | Check network: can the pod reach `192.168.1.124:8200`? Check firewall |
| ExternalSecret errors after Vault or VM restart | Vault is sealed; run `vault operator unseal` |
| ExternalSecret shows "SecretSyncError" | `kubectl describe externalsecret <name>`; usually auth or path issue |
| SecretStore not Valid / `permission denied` on login | Role's bound service account name/namespace must match `serviceAccountRef` and the store's namespace |
| Vault auth fails | Verify kubernetes_ca_cert and token_reviewer_jwt are correct; check role binding |
| Secret not updating | Check `refreshInterval`; verify Vault has the new value; check ESO logs |
| Pod can't read secret | Verify secret name/key match deployment env refs; check pod events |

### Debug commands

```bash
# ESO controller logs
kubectl logs -n external-secrets -l app.kubernetes.io/name=external-secrets

# Vault auth debug
vault read auth/kubernetes/role/sample-app

# Check SecretStore status
kubectl get secretstore vault-backend -o yaml
```

---

## 5. CV Deliverables Checklist

- [ ] Vault running on the Debian host with KV v2 engine
- [ ] Kubernetes auth configured with least-privilege policies
- [ ] ESO installed and a per-namespace SecretStore created and Valid
- [ ] At least one app migrated from K8s Secret to ExternalSecret
- [ ] Secret rotation demo documented
- [ ] Audit log enabled and sample entries shown
- [ ] All manifests in GitOps repo, managed by ArgoCD
- [ ] README with architecture diagram and "production gaps"

---

## 6. "Production Gaps" (what to say in interviews)

- **Simplified storage and unseal:** File storage, one unseal key share, root token used for admin. Production needs Raft storage, multiple unseal key holders (or auto-unseal via a cloud KMS/HSM), and no routine use of the root token.
- **Manual unseal after restart:** Every restart, including host reboots, needs a human. Auto-unseal solves this.
- **Vault shares a machine with the hypervisor:** compromising the host exposes Vault and the VM disks. Production separates the secrets store from the compute hosts.
- **HA:** Single Vault instance. Production needs 3+ nodes with Raft consensus.
- **TLS:** HTTP only, so service account JWTs travel unencrypted on the LAN. Production needs TLS on Vault and between Vault and ESO.
- **Long-lived reviewer token:** Vault uses a non-expiring service account token to verify logins. Production would prefer short-lived tokens (JWT auth, or Vault in-cluster).
- **Secret rotation:** Manual rotation demo. Production needs automated rotation (Vault dynamic secrets, database credential rotation).
- **Backup:** No backup strategy. Production needs Vault snapshots and disaster recovery.
- **Policy management:** Policies written by hand. Production would use Terraform for Vault config (Vault as code).
- **Network security:** Vault on same LAN. Production would use network policies, private endpoints, or service mesh (Tier 3).

---

## 7. Bonus: Vault as Code with Terraform

If you want to go further, manage Vault configuration (engines, policies, auth roles, secrets) with Terraform using the Vault provider:

```hcl
provider "vault" {
  address = "http://192.168.1.124:8200"
  # Pass the token via the VAULT_TOKEN environment variable, not a committed .tfvars file
}

resource "vault_mount" "secret" {
  path = "secret"
  type = "kv-v2"
}

resource "vault_policy" "sample_app" {
  name   = "sample-app"
  policy = file("policies/sample-app.hcl")
}
```

This is a great talking point: "I manage both Kubernetes and Vault configuration as code, with Terraform for Vault and ArgoCD for Kubernetes."

Two cautions: Terraform state can contain secret values in plaintext, so keep the state file out of Git (use a protected backend), and manage only engines, policies and auth roles with Terraform, not the actual secret values.

---

## 8. Resources

- Vault docs: https://developer.hashicorp.com/vault/docs
- External Secrets Operator: https://external-secrets.io
- Vault Kubernetes auth: https://developer.hashicorp.com/vault/docs/auth/kubernetes
- Reloader (auto-restart on secret change): https://github.com/stakater/Reloader
- Vault Terraform provider: https://registry.terraform.io/providers/hashicorp/vault/latest/docs