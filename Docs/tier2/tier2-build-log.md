# Tier 2 Build Log: Vault + External Secrets Operator

Record of what was actually built, in order, with the problems hit along the way.
Started 2026-12-07. Companion to `tier0-build-log.md` and the Tier 2 guide (`tier2-vault-secrets.md`, the plan).

> Sections marked **(reconstructed)** were done before this log was written. The commands are what the setup
> needs, but check them against your shell history and correct them where you did something different.

---

## 1. Result

Secrets live in Vault, not in Git. A Vault on the Debian host (TLS, file storage) is read by External Secrets Operator
(ESO) in the k3s cluster, which creates the Kubernetes Secret `test-app-db` in both `development` and `production`.
Each environment authenticates with its own Vault role, and the dev role cannot read prod's path.
Rotating a value in Vault reaches the cluster Secret within about a minute, with no commit and no `kubectl apply`.

```
Debian host 192.168.1.124 (br0)
└── Vault 2.2.2   https://192.168.1.124:8200   (file storage, shamir 5/3, KV v2 at secret/)
        ▲  Kubernetes auth (TokenReview against https://192.168.1.101:6443)
        │
k3s cluster (vm-control .101, vm-worker-1 .102, vm-worker-2 .103)
├── ns external-secrets   ESO (Helm chart via ArgoCD)
├── ns development        SecretStore "vault" (role test-app-dev)  → ExternalSecret → Secret test-app-db
└── ns production         SecretStore "vault" (role test-app-prod) → ExternalSecret → Secret test-app-db
```

## 2. Environment

| Item | Value |
|---|---|
| Vault host | Debian 13 (trixie), `192.168.1.124` (bridge `br0`) |
| Vault version | 2.2.2, storage `file`, `ui = true` |
| Vault address | `https://192.168.1.124:8200` |
| TLS | Self-signed cert `/opt/vault/tls/tls.crt`, CN/SAN `vault.homelab.local`, `vault`, IP `192.168.1.124` |
| Workstation | Windows 11 + WSL2 Debian, fish shell |
| Repo | `Homelab` on GitHub, branch `master` |
| Secret paths | `secret/test-app/dev/db`, `secret/test-app/prod/db` (KV v2) |
| Vault roles/policies | `test-app-dev` (reads dev path), `test-app-prod` (reads prod path) |
| ESO | Helm chart `external-secrets` (`targetRevision: 2.*`, pin after first sync), API `external-secrets.io/v1` |

## 3. Steps

### 3.1 Install Vault on the host

HashiCorp apt repository, then the package (run on the host, bash):

```bash
wget -O- https://apt.releases.hashicorp.com/gpg | sudo gpg --dearmor --yes -o /usr/share/keyrings/hashicorp-archive-keyring.gpg
echo "deb [arch=amd64 signed-by=/usr/share/keyrings/hashicorp-archive-keyring.gpg] https://apt.releases.hashicorp.com trixie main" | sudo tee /etc/apt/sources.list.d/hashicorp.list
sudo apt update
sudo apt install -y vault
```

Vault runs as a systemd service on the host, outside the cluster and not in Docker (Docker next to a libvirt
bridge can break VM networking, see Tier 0).

### 3.2 TLS and config (reconstructed)

The package creates a default self-signed cert in `/opt/vault/tls/` with CN `Vault` and **no SANs**. A client connecting by IP
needs the IP in the SANs, so the cert was replaced with one for `vault.homelab.local` that includes `192.168.1.124`.

```bash
sudo openssl req -x509 -newkey rsa:4096 -nodes -days 3650 \
  -keyout /opt/vault/tls/tls.key -out /opt/vault/tls/tls.crt \
  -subj "/CN=vault.homelab.local" \
  -addext "subjectAltName=DNS:vault.homelab.local,DNS:vault,IP:192.168.1.124"
sudo chown vault:vault /opt/vault/tls/tls.key /opt/vault/tls/tls.crt
sudo chmod 600 /opt/vault/tls/tls.key
```

`/etc/vault.d/vault.hcl` (listener section uses the cert; check the storage path against your file):

```hcl
ui            = true
disable_mlock = true

storage "file" {
  path = "/opt/vault/data"
}

listener "tcp" {
  address       = "0.0.0.0:8200"
  tls_cert_file = "/opt/vault/tls/tls.crt"
  tls_key_file  = "/opt/vault/tls/tls.key"
}

api_addr = "https://192.168.1.124:8200"
```

```bash
sudo systemctl enable --now vault
sudo systemctl restart vault      # after any cert or config change
```

![vault service started on the host](<../pictures/tier2/vault/setup/start_vault_server.png>)

> `systemctl start vault` and `systemctl status vault` on the host: `Active: active (running)`, storage `file`, Version 2.2.2, `vault server -config=/etc/vault.d/vault.hcl`.

The cert is valid 10 years but is **pinned to 192.168.1.124**: if the host IP changes, TLS verification breaks.

### 3.3 Client setup on the laptop (WSL, fish)

Vault CLI uses the cert as a trust file. `sudo` cannot be used through a one-shot `ssh host 'sudo cat ...'`
(no terminal for the password), so copy it in two steps:

```bash
# on the host
sudo cp /opt/vault/tls/tls.crt ~/tls.crt && sudo chown chief:chief ~/tls.crt
```
```fish
# on the laptop
scp chief@192.168.1.124:~/tls.crt ~/vault-ca.crt
chmod 644 ~/vault-ca.crt           # a public cert; it must be readable by your user
openssl x509 -in ~/vault-ca.crt -noout -subject -ext subjectAltName   # check the SANs

set -Ux VAULT_ADDR   https://192.168.1.124:8200
set -Ux VAULT_CACERT /home/Chief/vault-ca.crt      # note: /home/Chief, capital C
vault status
```

### 3.4 Initialise and unseal

```fish
vault operator init -key-shares=5 -key-threshold=3 > ~/vault-init.txt
chmod 600 ~/vault-init.txt         # then move the contents to a password manager and delete the file
vault operator unseal              # three times, a different key each time
vault login                        # Initial Root Token
vault status                       # Sealed: false
```

![vault CLI on the laptop](<../pictures/tier2/vault/setup/vault_install_laptop.png>)

> `vault version` on the laptop (WSL): Vault 2.2.2, repo on `/mnt/c/Users/ilyes/Homelab`.

The 5 keys and the root token are **never** committed to Git (the repo is public on GitHub) and never pasted into chats.

### 3.5 Vault configuration for Kubernetes: `Scripts/vault-k8s-setup.sh`

The guide's commands use bash heredocs, which fish does not support, so they were put in one idempotent script run with bash:

```fish
bash Scripts/vault-k8s-setup.sh
```

It does the following:
1. Checks that Vault is reachable, unsealed and logged in, and that kubectl works.
2. Enables the KV v2 engine at `secret/` and writes the two demo secrets.
3. Enables the `kubernetes` auth method and creates the `vault-auth` service account (with `system:auth-delegator`) and a long-lived token Secret so Vault can verify logins.
4. Configures `auth/kubernetes/config` with the API server `https://192.168.1.101:6443` and the cluster CA.
5. Creates policies `test-app-dev` / `test-app-prod` and roles of the same name, bound to service account `eso-vault` in `development` / `production` only.

### 3.6 External Secrets Operator (all in Git, deployed by ArgoCD)

- `argocd/external-secrets.yaml`: Helm chart from `https://charts.external-secrets.io`, namespace `external-secrets`, `ServerSideApply=true`.
- `Demos/test-app/base/`: `eso-serviceaccount.yaml` (`eso-vault`), `vault-ca.yaml` (ConfigMap with the **public** cert), `secretstore.yaml`, `externalsecret.yaml`.
- Overlays set the Vault role and path per environment with JSON patches.
- Both test-app Applications have a `retry` block, so they recover if they sync before the ESO CRDs exist.

The CA ConfigMap was generated from the real cert, not hand-written:

```fish
kubectl create configmap vault-ca --from-file=ca.crt=$HOME/vault-ca.crt --dry-run=client -o yaml > Demos/test-app/base/vault-ca.yaml
```

Order of operations: apply the ESO Application first, wait for its pods, then push the manifests that use the CRDs.

![ArgoCD applications after the ESO rollout](<../pictures/tier2/vault/pods/argocd_pods.png>)

> The ArgoCD Applications `external-secrets`, `test-app-dev` and `test-app-prod`, all Healthy and Synced.

### 3.7 Verification

```fish
kubectl get pods -n external-secrets                       # 3 pods Running
kubectl get secretstore,externalsecret -n development      # Valid / SecretSynced
kubectl get secretstore,externalsecret -n production
kubectl get secret test-app-db -n development -o jsonpath='{.data.username}' | base64 -d   # dev-user
kubectl get secret test-app-db -n production  -o jsonpath='{.data.username}' | base64 -d   # prod-user
```

Observed on 2026-12-07: both SecretStores `Valid` (`ReadWrite`), both ExternalSecrets `SecretSynced`, values `dev-user` and `prod-user`.

![all pods across the cluster](<../pictures/tier2/vault/pods/kubectl.png>)

> `kubectl get pods -A -o wide`: the three ESO pods Running in `external-secrets`, plus the `api`/`web` pods in `development` and `production`.

The decoded usernames in each namespace show `dev-user` and `prod-user`, which proves per-environment isolation (see the rotation demo below).

### 3.8 Rotation demo

```fish
vault kv put secret/test-app/dev/db username="dev-user" password="rotated-789"   # KV version 3
# about 1-2 minutes later (refreshInterval: 1m)
kubectl get secret test-app-db -n development -o jsonpath='{.data.password}' | base64 -d; echo
# rotated-789
```

![secret rotation in Vault and a rollout restart](<../pictures/tier2/vault/secret rotation/secret_rotation.png>)

> The decoded usernames in both namespaces (`dev-user` / `prod-user`), a `kubectl rollout restart` so the pods pick up the new env value, and `vault kv put` bumping the dev secret to version 3.

![rotated password served by the cluster Secret](<../pictures/tier2/vault/secret rotation/verification.png>)

> About a minute later, the dev Secret serves the rotated password `rotated-789`.

Running pods keep the old environment value until they restart (env vars are read at startup).
`kubectl rollout restart` works but is imperative; ArgoCD `selfHeal` may revert the `restartedAt` annotation and cause a second rollout.
The GitOps-friendly fix is a tool such as Reloader, or mounting the Secret as a volume.

### 3.9 Scaling demo (prod 2 → 3 replicas)

The GitOps way to scale: edit the overlay in Git, commit, and let ArgoCD sync. The prod overlay's
`replicas` for `api` and `web` went from 2 to 3:

```fish
nvim Demos/test-app/overlays/prod/kustomization.yaml   # count: 2 → 3, twice
git diff
```

![git diff of the prod overlay, replicas 2 → 3](<../pictures/tier2/vault/replicas/switch_replicas_from_2_to_3.png>)

> `git diff` of `Demos/test-app/overlays/prod/kustomization.yaml`: `count: 2` → `count: 3` for both the `api` and `web` Deployments.

After the commit, ArgoCD rolled out the third replica of each Deployment. The resource tree shows
the new ReplicaSets (`rev:2`) and pods coming up, while the ExternalSecret `test-app-db`, the
SecretStore `vault`, the Services and the Ingress stay untouched — no `kubectl scale`, no drift:

![ArgoCD resource tree for test-app-prod after the scale-up](<../pictures/tier2/vault/replicas/verify_changes_in_argocd.png>)

### 3.10 App demo: load balancing in prod

With three replicas per Deployment, repeated requests to `prod.test-app.local` rotate across the
pods. A fish loop curling the API six times shows the `hostname` cycling through the three api pods:

![six curls rotating across the three api pods](<../pictures/tier2/vault/app demo/bash_load_balancing_verification.png>)

Refreshing the web page in the browser lands on a different web pod (and a different api pod behind
it) each time:

| Hit | Web pod | API pod |
|---|---|---|
| 1 | `web-84669bbd8d-q6hzw` | `api-dbc5c4b68-8pl4f` |
| 2 | `web-84669bbd8d-hgh8x` | `api-dbc5c4b68-9c8kx` |
| 3 | `web-84669bbd8d-q6hzw` | `api-dbc5c4b68-tdskw` |

![browser hit 1](<../pictures/tier2/vault/app demo/prod_load_balacing_node1.png>)

![browser hit 2](<../pictures/tier2/vault/app demo/prod_load_balacing_node2.png>)

![browser hit 3](<../pictures/tier2/vault/app demo/prod_load_balancing_node3.png>)

## 4. Problems hit and what fixed them

Optional screenshot: the `x509: certificate signed by unknown authority` error and the `openssl x509 ... -subject -ext subjectAltName` comparison, saved as `../pictures/tier2-tls-debug.png`. It makes a good "debugging" story.

| Problem | Cause | Fix |
|---|---|---|
| `Error loading CA File: open /home/chief/vault-ca.crt` | `VAULT_CACERT` pointed at a nonexistent path (`/home/chief`, but WSL home is `/home/Chief`) | Correct the path; set with `set -Ux` |
| `Client sent an HTTP request to an HTTPS server` | `VAULT_ADDR` used `http://` but Vault serves TLS | Use `https://` |
| CA file unreadable | File was owned by root with mode 600 (copied with sudo) | `sudo chown Chief:Chief` and `chmod 644` (it's a public cert) |
| `x509: certificate signed by unknown authority` | Local CA file was the package's old default cert; the server had been given a new one | Copy the cert actually in `tls_cert_file` (`/opt/vault/tls/tls.crt`) from the host |
| `scp`/`ssh ... sudo cat > file` produced an empty, unparsable file | sudo needs a terminal for its password; the `>` redirect truncated the file anyway | Copy on the host first, then `scp` |
| `Vault is sealed` (503) on `vault login` | Login ran before unsealing | Unseal with 3 keys first |
| `vault status` showed `Initialized: false` | Fresh Vault after the cert/config changes | `vault operator init` (5 shares, threshold 3), keys stored safely |
| Guide commands wouldn't run in fish | Heredocs (`<<EOF`) and `VAR=$(...)` are bash syntax; pasting also lost indentation in YAML | Put them in a script, run with `bash` |
| `cp: cannot create regular file '~/Homelab/Scripts/'` | The repo is on the Windows side, not in the WSL home | Use `/mnt/c/Users/ilyes/Homelab/...` |
| "No resources found" right after pushing | ArgoCD polls Git about every 3 minutes | `argocd app sync <app>` or wait |
| Host unreachable at `.123` / `.124` (earlier, Tier 0) | DHCP address changes at power-on; reservation not yet applied | Router reservation (MAC `4c:ed:fb:c2:e1:aa`), then a static address on `br0` |

## 5. Operating notes

- **Vault re-seals after every service restart or host reboot** (file storage, no auto-unseal). Until it is unsealed, ESO reports errors; existing Secrets keep working but stop refreshing.
  Unseal with `vault operator unseal` three times.
- The root token is for setup only. The cluster authenticates through Kubernetes auth with the narrow per-environment policies.
- Back up `/opt/vault/data` (and keep the unseal keys somewhere separate); losing the keys makes the data unrecoverable.
- Cert is pinned to `192.168.1.124`: keep that address permanent.
- ArgoCD may show an `ExternalSecret` as OutOfSync because of CRD defaults; if that happens, add an `ignoreDifferences` rule.
- Windows git may warn about LF/CRLF. Add a `.gitattributes` with `*.sh text eol=lf` so shell scripts keep Linux line endings.

## 6. Production gaps (what to say in an interview)

- Single node, file storage, no HA or Raft, no automated backup of Vault data.
- Manual unseal with all key shares held by one person; production uses auto-unseal (cloud KMS or HSM) or splits keys between people.
- Self-signed cert and a distributed CA file; production uses a proper internal PKI with short-lived certs and rotation.
- A long-lived `vault-auth` service account token that never expires; production prefers short-lived tokens or Vault in-cluster.
- Root token used for setup and no audit log yet (Phase 6 of the guide).
- No automatic pod restart on secret change (needs Reloader or similar).
- The demo secrets are fake values; policies are read-only and per environment, which is the part that carries over.

## 7. Open items

- [ ] Static IP on the host (`192.168.1.124`), then redo the `vm-control` snapshot in `shutoff` state and set autostart on both workers
- [ ] Pin the ESO chart version (`argocd app get external-secrets`)
- [ ] `.gitattributes` for `*.sh`
- [ ] Audit logging (Phase 6) and Vault backup
- [ ] Remaining captures: `vault status` after unsealing, the `vault-k8s-setup.sh` output, the Vault UI secrets, and the SecretStore/decoded-username checks (images go in `Docs/pictures/tier2/vault/`)
- [ ] README: GitOps scaling demo (prod 2 → 3 replicas) and a short recording of dev/prod in the browser
- [ ] Update the Tier 2 guide so it describes TLS, `.124`, the 5/3 key split and the dev/prod structure
- [ ] Next: Tier 3 (Linkerd + Flagger)
