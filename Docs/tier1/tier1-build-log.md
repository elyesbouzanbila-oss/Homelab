# Tier 1 Build Log: k3s Cluster + ArgoCD GitOps

A record of what I actually did to build Tier 1, what went wrong, and why. Same
shape as the Tier 0 log: environment, status, then the work in order, with the
mistakes kept in instead of cleaned up. Screenshots live in
`Docs/pictures/tier1/`.

Last updated: 2026-12-05

---

## 1. Environment

| Item | Value |
|---|---|
| Workstation | OMEN 16 laptop, Windows 11 Pro, Ryzen 9 8940HX, 16 GB RAM |
| Working shell | WSL2, Debian 13 (trixie), kernel 6.18, `fish` 4.0.2 |
| Cluster host | `homelab-host` (Debian 13, kernel 6.12), the host from Tier 0 |
| VMs | Ubuntu 24.04.5 LTS cloud image, 2 vCPU / 4 GB / 30 GB each on `br0` (workers later shrunk to 2.5 GB in Tier 4) |
| k3s version | `v1.37.3+k3s1` (all three nodes) |
| Container runtime | `containerd://2.3.7-k3s1` |
| Ingress | Traefik (bundled with k3s), `web` entrypoint on :80 |
| GitOps | ArgoCD, installed from the `stable` install manifest |
| Git host | GitHub — `elyesbouzanbila-oss/Homelab`, branch `master` |

Cluster layout (unchanged from the guide):

| Node | IP | Role | OS image |
|---|---|---|---|
| `vm-control` | 192.168.1.101 | control-plane | Ubuntu 24.04.5 LTS |
| `vm-worker-1` | 192.168.1.102 | agent | Ubuntu 24.04.5 LTS |
| `vm-worker-2` | 192.168.1.103 | agent | Ubuntu 24.04.5 LTS |

---

## 2. Status

- [x] `vm-control` reachable by SSH (the open item carried over from Tier 0)
- [x] ufw configured on all three nodes (deny incoming, allow SSH + LAN + pod/service CIDRs)
- [x] k3s server installed and running on `vm-control`
- [x] `vm-worker-1` and `vm-worker-2` joined the cluster
- [x] `kubectl get nodes` shows 3 nodes, all `Ready`
- [x] kubeconfig taken off the cluster and used from WSL2 (`~/.kube/homelab.yaml`)
- [x] `kubectl`, `helm` and `argocd` CLIs installed
- [x] ArgoCD installed; all 7 pods `Running`
- [x] ArgoCD UI reached over `kubectl port-forward`, admin password changed
- [x] test-app images built and pushed to `ghcr.io` by CI
- [x] `Demos/test-app` restructured into Kustomize `base/` + `overlays/{dev,prod}`
- [x] Two ArgoCD Applications (`test-app-dev`, `test-app-prod`) syncing automatically
- [x] `development` and `production` namespaces created by ArgoCD itself
- [x] GitOps loop proven: edit replicas in Git → push → ArgoCD syncs → pods change
- [x] Read-only ServiceAccount + RBAC proof (`kubectl auth can-i` yes/no)
- [x] Tailscale installed on the host (optional Tier 0 item)
- [x] `argocd-initial-admin-secret` deleted after the password change
- [x] Bootstrap script (`Scripts/bootstrap-tier1.sh`) and App of Apps (`argocd/root.yaml`) — added later, see commit `b2e9b1b`
- [x] `Scripts/` and `Configs/` populated (later tiers added the Vault, Linkerd and GPU scripts)

---

## 3. What I did, in order

### 3.1 Confirm the VMs and set the firewall (Phase 1 / 5.1)

First thing was the Tier 0 carry-over: `vm-control` had failed SSH after its
rebuild. It answered this time, so all three VMs were up and reachable:

```bash
ssh chief@192.168.1.101   # vm-control
ssh chief@192.168.1.102   # vm-worker-1
ssh chief@192.168.1.103   # vm-worker-2
```

Then ufw on each node, in the order the guide gives:

```bash
sudo ufw default deny incoming
sudo ufw default allow outgoing
sudo ufw allow 22/tcp
sudo ufw allow from 192.168.1.0/24    # LAN: SSH, API :6443, NodePorts
sudo ufw allow from 10.42.0.0/16      # pod CIDR
sudo ufw allow from 10.43.0.0/16      # service CIDR
sudo ufw enable
```

The pod and service CIDR rules matter more than they look: without them the
kubelet can reach the API but pods can't talk to each other across nodes, and
the symptom is odd DNS and flannel failures rather than an obvious firewall
block.

![ufw on vm-control](<../pictures/tier1/firewall config/control/Screenshot 2026-12-04 203315.png>)

![ufw on vm-worker-1](<../pictures/tier1/firewall config/worker 1/Screenshot 2026-12-04 203324.png>)

![ufw on vm-worker-2](<../pictures/tier1/firewall config/worker 2/Screenshot 2026-12-04 203330.png>)

Resulting rules, one shot per node:

![ufw status on vm-control](<../pictures/tier1/firewall config/control/Screenshot 2026-12-04 203615.png>)

![ufw status on vm-worker-1](<../pictures/tier1/firewall config/worker 1/Screenshot 2026-12-04 203648.png>)

![ufw status on vm-worker-2](<../pictures/tier1/firewall config/worker 2/Screenshot 2026-12-04 203708.png>)

### 3.2 Install the k3s server (Phase 2.1)

On `vm-control` only:

```bash
curl -sfL https://get.k3s.io | sh -
```

That installed k3s as a systemd unit and dropped `kubectl`, `crictl` and `ctr`
symlinks in `/usr/local/bin`.

```bash
sudo systemctl status k3s
sudo k3s kubectl get nodes
# NAME         STATUS   ROLES           AGE   VERSION
# vm-control   Ready    control-plane   26s   v1.37.3+k3s1
```

The startup log had a burst of `Unhandled Error` / 503 lines for
`v1beta1.metrics.k8s.io` ("loading OpenAPI spec … service unavailable"). That was
metrics-server not being ready yet; it cleared on its own and was not an
installation problem.

![k3s server install and verification](<../pictures/tier1/k3s install & config/install/install-and-verification.png>)

### 3.3 Join the workers (Phase 2.2–2.4)

The join token is a real credential, so it stays out of Git and out of this log.
Read it on `vm-control`:

```bash
sudo cat /var/lib/rancher/k3s/server/node-token
```

Then on each worker, pointing at the control plane's IP and :6443:

```bash
curl -sfL https://get.k3s.io | \
  K3S_URL=https://192.168.1.101:6443 K3S_TOKEN=<token> sh -
```

![reading the node token on vm-control](<../pictures/tier1/k3s install & config/join/join-token-gen.png>)

![vm-worker-1 joining](<../pictures/tier1/k3s install & config/join/worker1-join.png>)

![vm-worker-2 joining](<../pictures/tier1/k3s install & config/join/worker2-join.png>)

Verification on the control plane:

```bash
sudo k3s kubectl get nodes -o wide
```

```
NAME          STATUS   ROLES           AGE    VERSION        INTERNAL-IP
vm-control    Ready    control-plane   7m17s  v1.37.3+k3s1   192.168.1.101
vm-worker-1   Ready    <none>          3m6s   v1.37.3+k3s1   192.168.1.102
vm-worker-2   Ready    <none>          2m21s  v1.37.3+k3s1   192.168.1.103
```

![cluster verification from the control plane](<../pictures/tier1/k3s install & config/join/verification.png>)

**Details worth keeping:** the join command replaced the SSH session's
connection — both workers printed `Connection to 192.168.1.1xx closed by remote
host` right after `[INFO] systemd: Starting k3s-agent`. That was the k3s installer
restarting networking; the agent came up fine and the node showed `Ready`
seconds later.

### 3.4 kubeconfig on the laptop (Phase 2.5)

`vm-control`'s kubeconfig points at `127.0.0.1:6443`, which is useless from
outside the VM. Copied it out and rewrote the server address:

```bash
mkdir -p ~/.kube
ssh chief@192.168.1.101 'sudo cat /etc/rancher/k3s/k3s.yaml' \
  | sed 's/127.0.0.1/192.168.1.101/' > ~/.kube/homelab.yaml
chmod 600 ~/.kube/homelab.yaml
```

Because this shell is `fish`, not bash, the profile line is a universal
variable rather than an `export`:

```fish
set -eg KUBECONFIG                       # drop the global var that was shadowing it
set -Ux KUBECONFIG $HOME/.kube/homelab.yaml
```

```bash
kubectl get nodes
```

Kubeconfig stays outside the repo — it's a credential (rule 2).

![kubeconfig on the laptop](<../pictures/tier1/k3s install & config/join/laptop-config.png>)

### 3.5 Install ArgoCD (Phase 3.1–3.2)

```bash
kubectl create namespace argocd
kubectl apply -n argocd --server-side --force-conflicts \
  -f https://raw.githubusercontent.com/argoproj/argo-cd/stable/manifests/install.yaml
```

`--server-side --force-conflicts` is not optional here: a plain `kubectl apply`
dies on ArgoCD's CRDs with `metadata.annotations: Too long`, because the
last-applied-configuration annotation exceeds the 256 KB limit.

Pods took roughly five minutes on 2 vCPU nodes. `argocd-application-controller`
sat in `CreateContainerConfigError` for a few seconds before going `Running`,
which is the projected secret volume not being populated yet:

```bash
kubectl wait --for=condition=Ready pods --all -n argocd --timeout=300s
kubectl get pods -n argocd -o wide
```

All seven pods `Running`, spread across both workers.

![ArgoCD install](<../pictures/tier1/argocd deployment/deployment.png>)

### 3.6 Reach the UI and change the password (Phase 3.2)

```bash
kubectl port-forward svc/argocd-server -n argocd 8080:443
```

Then `https://localhost:8080`, user `admin`, password from
`argocd-initial-admin-secret`. First attempt to port-forward from *inside*
`vm-control` failed:

```
WARN Unable to read /etc/rancher/k3s/k3s.yaml
error: error loading config file "/etc/rancher/k3s/k3s.yaml": permission denied
```

That's just the non-root user not being able to read the admin kubeconfig. The
port-forward belongs on the laptop, where `KUBECONFIG` is already set — no
`sudo` needed.

Password changed in the UI right after the first login (screenshot below),
so the initial secret is no longer the way in. `argocd-initial-admin-secret`
has since been deleted.

![port-forward to the ArgoCD server](<../pictures/tier1/argocd deployment/portforward.png>)

![ArgoCD UI after login](<../pictures/tier1/argocd deployment/argocd-web-UI.png>)

![admin password changed](<../pictures/tier1/argocd deployment/updated-the-password.png>)

### 3.7 Build and push the test-app images (CI)

Deploying `Demos/test-app` needed images that the cluster could pull, so
`.github/workflows/build-test-app.yml` builds both services with
`docker/build-push-action` and pushes to GitHub's registry:

```
ghcr.io/elyesbouzanbila-oss/test-app-api:<version>
ghcr.io/elyesbouzanbila-oss/test-app-api:sha-<sha>
ghcr.io/elyesbouzanbila-oss/test-app-web:<version>
ghcr.io/elyesbouzanbila-oss/test-app-web:sha-<sha>
```

Triggered by a push to `master` that touches `Demos/test-app/api/**` or
`Demos/test-app/web/**`, or manually with a `version` input. `GITHUB_TOKEN` with
`packages: write` does the login, so no long-lived registry credential exists
anywhere. The manifests pin `:1.0.0`, which matches the workflow's default
version.

### 3.8 Kustomize base + overlays, then two Applications (Phase 4 / 5.1)

The manifests started flat, then became Kustomize once the dev/prod split was
wanted:

```
Demos/test-app/
├── base/
│   ├── kustomization.yaml     api.yaml, web.yaml, ingress.yaml
│   ├── api.yaml               3 replicas, probes, resource limits, hardened securityContext
│   ├── web.yaml               2 replicas, API_URL=http://api:8080
│   ├── ingress.yaml           host test-app.local, Traefik web entrypoint
│   └── namespace.yaml
└── overlays/
    ├── dev/kustomization.yaml   namespace development, 1/1 replicas, host dev.test-app.local
    └── prod/kustomization.yaml  namespace production, 3/3 replicas, host prod.test-app.local
```

The patches only touch the Ingress host; replicas are set with the `replicas:`
field so Kustomize owns that number and the base stays a single source.

Two ArgoCD Applications, one per environment, both fully automated:

```yaml
  source:
    repoURL: https://github.com/elyesbouzanbila-oss/Homelab.git
    targetRevision: master
    path: Demos/test-app/overlays/dev      # or overlays/prod
  syncPolicy:
    automated: {prune: true, selfHeal: true}
    syncOptions: [CreateNamespace=true]
```

`CreateNamespace=true` is why `development` and `production` exist without me
creating them by hand — ArgoCD creates the namespace as part of the sync.

![namespaces before](<../pictures/tier1/Namespaces/pre-namespaces.png>)

![namespaces after sync](<../pictures/tier1/Namespaces/post-namespaces.png>)

![development and production namespaces](<../pictures/tier1/Namespaces/Creating-dev-prod.png>)

The test-app in both environments:

![ArgoCD Application tree](<../pictures/tier1/argocd deployment/app-deplyoment/app.png>)

![pods landed on the workers](<../pictures/tier1/argocd deployment/app-deplyoment/app-pods-landed.png>)

### 3.9 Prove the GitOps loop (Phase 4.4)

The point of the whole tier: change Git, watch the cluster follow.

1. Edited the replica count in `overlays/prod/kustomization.yaml`.
2. Committed and pushed to `master`.
3. ArgoCD detected the new commit and synced without any `kubectl` command.
4. `kubectl get pods -n production` showed the new pods.

Then the rejection test: `kubectl scale` a Deployment by hand and watch
`selfHeal` put it back. That is the behaviour rule 8 in `AGENTS.md` exists to
respect — arguing with ArgoCD in `kubectl` is pointless, the manifest wins.

![changed replica count](<../pictures/tier1/argocd deployment/app-deplyoment/change-the-replicas.png>)

![ArgoCD picked up the change](<../pictures/tier1/argocd deployment/app-deplyoment/argocd-handels-automatic-updates.png>)

![moved the app to dev and prod overlays](<../pictures/tier1/Namespaces/Kustomize/moved-app-to-prod-and-dev.png>)

![pods check](<../pictures/tier1/Namespaces/Kustomize/pods-check.png>)

![replica change picked up by ArgoCD](<../pictures/tier1/Namespaces/Kustomize/changed-replica-count-for-testing.png>)

![ArgoCD adds more pods](<../pictures/tier1/Namespaces/Kustomize/argocd-picksup-the-changes-and-adds-more-pods.png>)

![test the app through the ingress](<../pictures/tier1/argocd deployment/app-deplyoment/test-the-app.png>)

![cluster verification](<../pictures/tier1/argocd deployment/verification.png>)

### 3.10 RBAC: a read-only identity (Phase 5.2)

Configured least privilege, then proved it rather than assuming it:

```bash
kubectl create serviceaccount readonly-user
kubectl create clusterrolebinding readonly-binding \
  --clusterrole=view --serviceaccount=default:readonly-user

kubectl auth can-i get pods    --as=system:serviceaccount:default:readonly-user  # yes
kubectl auth can-i delete pods --as=system:serviceaccount:default:readonly-user  # no
```

The point of the pair of checks is that `no` is the interesting answer. A role
binding that only shows `yes` proves nothing about what it blocks.

![read-only service account and can-i test](<../pictures/tier1/RBAC/create-serviceuser-and-test.png>)

---

## 4. Useful commands (reference)

```bash
# Cluster
kubectl get nodes -o wide
kubectl get pods -A
kubectl get pods -n argocd -o wide
kubectl get applications -n argocd

# ArgoCD access
kubectl port-forward svc/argocd-server -n argocd 8080:443
argocd login localhost:8080 --username admin --insecure
argocd app list
argocd app get test-app-dev
argocd app sync test-app-dev          # manual sync when automated is off

# Kustomize, before it reaches the cluster
kubectl kustomize Demos/test-app/overlays/dev
kubectl kustomize Demos/test-app/overlays/prod

# Firewall
sudo ufw status numbered

# k3s service logs
sudo journalctl -u k3s --no-pager | tail -50          # server
sudo journalctl -u k3s-agent --no-pager | tail -50    # agent
```

---

## 5. Open items

- **`argocd/test-app.yaml` is stale.** It still points at `path:
  Demos/test-app/k8s` in namespace `test-app`. That directory was renamed to
  `base/` and the environments moved to `overlays/`, so this Application has
  nothing to sync. It predates `test-app-dev.yaml` / `test-app-prod.yaml` and
  should either be deleted or repointed before it's committed as-is.
- **Host IP discrepancy — reconciled.** This session reached `homelab-host` at
  `192.168.1.123`, while the Tier 0 log and `AGENTS.md` record `.124`. Every later
  session (Tier 2 onward) reaches the host and Vault at `192.168.1.124`, so `.124`
  is the address; the router reservation is still the open item (see Tier 0 log).
- **Stale SSH host key.** The first `ssh` to the host hit
  `REMOTE HOST IDENTIFICATION HAS CHANGED` for an old ECDSA entry. Expected
  after a rebuild, but the old key in `known_hosts` should be removed
  deliberately rather than bypassed with `StrictHostKeyChecking=no`.
- **Images pinned by hand.** They are pinned to `:1.0.0` in the base
  manifests. A code change alone won't redeploy anything — the tag has to be
  bumped in Git too, otherwise CI pushes a new image that no Deployment
  references.
- **Bootstrap path — since added.** `Scripts/bootstrap-tier1.sh` installs k3s and
  ArgoCD, and `argocd/root.yaml` is the App of Apps created by the child
  Applications. Rebuilding still needs the Tier 0 VM steps by hand.
- **No monitoring.** No Prometheus, no Grafana, no alerts. `kubectl top` only
  works because metrics-server came with k3s.

---

## 6. Mistakes and lessons log

| Problem | Cause | Fix |
|---|---|---|
| `ERROR: Invalid token '22/tcp'` from `ufw allow` | Pasted two `ufw allow` commands onto one line, so `22/tcp` and then `sudo ufw allow from …` were read as arguments to a single `allow` | Ran each rule as its own command; checked with `sudo ufw status numbered` |
| `-bash: token-from-2.2: No such file or directory` when joining a worker | Copied the guide line literally, including the `<token-from-2.2>` placeholder — bash read `<` as a redirect | Substituted the real token, stored it in a shell variable instead of retyping |
| `kubectl` on the laptop dialled `http://localhost:8080` and timed out | `KUBECONFIG` was never actually exported: the multiline paste left `kubectl` running without the variable set | Set it in the shell profile and re-checked with `echo $KUBECONFIG` before running `kubectl` |
| `case $- in … source: Error while reading file "~/.bashrc"` | Shell is `fish`; `export … >> ~/.bashrc` wrote a line the shell couldn't source, and fish has no `export` | Used fish syntax: `set -eg KUBECONFIG` then `set -Ux KUBECONFIG $HOME/.kube/homelab.yaml` |
| `set: successfully set universal 'KUBECONFIG'; but a global by that name shadows it` | An earlier `export` had created a global that outranked the universal | `set -eg KUBECONFIG` to remove the global, then re-set it |
| `port-forward` on `vm-control`: `permission denied` on `/etc/rancher/k3s/k3s.yaml` | Kubeconfig is `0600 root`; `kubectl` was run as `chief` | Ran the port-forward from the laptop instead, where `KUBECONFIG` points at a readable copy |
| `argocd-application-controller` in `CreateContainerConfigError` | Projected secret volume not populated yet, right after install | Waited; it went `Running` on its own. `kubectl wait --for=condition=Ready` without `--timeout` also hangs here |
| `error: lost connection to pod` from `port-forward` | `argocd-server` pod restarted (or the forward sat idle for ~20 min) | Re-ran `kubectl port-forward` |
| `REMOTE HOST IDENTIFICATION HAS CHANGED` for the host | Old ECDSA host key in `known_hosts` from before the rebuild | Removed the stale entry instead of disabling host key checking |
| Manifests first landed at `Demos/test-app/Demos/test-app/k8s` | Relative path collapse when moving files | Fixed with `git mv` into `Demos/test-app/k8s`, then again into `base/` + `overlays/` |

---

## 7. Production gaps (for the README)

- **Single control plane.** One server node and one etcd member; losing
  `vm-control` loses the cluster. Production wants 3+ control-plane nodes.
- **No HA control plane means no rolling upgrades.** A k3s version bump takes
  the API down.
- **Workers are unlabelled and untainted.** Nothing controls which node a pod
  lands on, so `argocd-server` and the app share workers with no affinity rules.
- **Plain-HTTP exposure.** Traefik sits on the LAN with no TLS and no cert-manager;
  the `.local` names rely on a hosts file.
- **No NetworkPolicies for the app.** ArgoCD ships its own, but `web`/`api` will
  accept traffic from anything in the cluster.
- **No pod disruption budgets or priority classes.** Draining a node takes the
  app down for the length of a reschedule.
- **Images pin `1.0.0` by hand.** No digest pinning, no Renovate, so upgrades are
  a manual tag edit that nothing verifies.
- **No observability.** No metrics, logs or alerts beyond `kubectl get` and the
  systemd journal.
- **Everything on one physical host.** The VMs, the hypervisor and (from Tier 2)
  Vault share a single point of failure and a single SSD.
