# Tier 1 Project: Kubernetes + GitOps on a VM Cluster

> **Goal:** Build a small k3s cluster across your VMs, deploy a sample app, and manage all cluster state from Git with ArgoCD.
> **What it proves:** VM provisioning, Kubernetes operations, declarative deployment, GitOps workflow.
> **Time estimate:** 1–2 weekends from scratch; about 1 weekend if you reuse an existing cluster (see below).

> **Already have a working cluster?** If you've already built a multi-node Kubernetes cluster (for example 1 control-plane + 2 workers on Ubuntu 24.04), **don't rebuild it**. Check that `kubectl get nodes` shows every node `Ready`, skim Phases 1–2 for anything you haven't set up (static IPs, SSH keys, firewall rules), then start at **Phase 3**. Spend your time on what's new: ArgoCD, the Git repo layout, the App of Apps pattern and the bootstrap script. Keep VM provisioning to a short paragraph in your README. Note that Phase 3 assumes k3s (it uses k3s's built-in Traefik ingress); on another distribution, adjust the Ingress section.

---

## 1. Overview

### What you're building

A 3-node Kubernetes cluster (k3s) running across VMs on your desktop hypervisor, with ArgoCD continuously syncing application manifests from a Git repository. A sample app (a simple API + frontend) is deployed, exposed via Ingress, and updated through Git commits.

### Hardware layout

| Machine | Role |
|---|---|
| Desktop (Debian + KVM, see Tier 0) | Hosts `vm-control`, `vm-worker-1`, `vm-worker-2`; also runs Vault from Tier 2 |
| Laptop (Windows 11 + WSL2) | Admin workstation: git, kubectl, helm, argocd CLI |

### VM sizing

| VM | vCPU | RAM | Disk | Purpose |
|---|---|---|---|---|
| `vm-control` | 2 | 4 GB | 30 GB | k3s server (control plane) + ArgoCD |
| `vm-worker-1` | 2 | 4 GB | 30 GB | k3s agent |
| `vm-worker-2` | 2 | 4 GB | 30 GB | k3s agent |

(These are created in Tier 0. Git hosting is GitHub, so there is no `vm-infra`.)

### Base OS

Debian 13 trixie running Headless on all VMs, with bridged networking so VMs get real LAN IPs and can reach each other. Tier 0 sets this up.

---
## 2. Prerequisites

- [ ] **Tier 0 complete:** three Ubuntu 24.04 VMs (`vm-control`, `vm-worker-1`, `vm-worker-2`) running on your Debian KVM host with real LAN IPs and SSH access
- [ ] A GitHub account
- [ ] Laptop has `kubectl`, `helm`, `git` installed
- [ ] Basic familiarity with Linux CLI, SSH, and YAML

### Install CLI tools on laptop (macOS/Linux)

```bash
# kubectl
curl -LO "https://dl.k8s.io/release/$(curl -L -s https://dl.k8s.io/release/stable.txt)/bin/linux/amd64/kubectl"
chmod +x kubectl && sudo mv kubectl /usr/local/bin/

# helm
curl https://raw.githubusercontent.com/helm/helm/main/scripts/get-helm-3 | bash

# argocd CLI
curl -sSL -o argocd https://github.com/argoproj/argo-cd/releases/latest/download/argocd-linux-amd64
chmod +x argocd && sudo mv argocd /usr/local/bin/
```

---

## 3. Step-by-Step Build

### Phase 1: Provision VMs

> **If you completed Tier 0, steps 1.1 to 1.3 are already done.** cloud-init set the hostnames, static IPs and your SSH key. Verify with `ssh <your-user>@192.168.1.101`, then continue at **1.4 Firewall basics**.

**1.1 Create VMs in your hypervisor**

- Create the 3 VMs with the sizing above (done in Tier 0).
- Use bridged networking (or a host-only + NAT setup with port forwarding — bridged is simpler).
- Note each VM's IP. Example IPs used throughout this guide:

```
host        192.168.1.100   (Debian host: Cockpit, Vault)
vm-control  192.168.1.101
vm-worker-1 192.168.1.102
vm-worker-2 192.168.1.103
```

**1.2 Base setup on every VM**

```bash
# On each VM
sudo apt update && sudo apt upgrade -y
sudo apt install -y curl wget git vim htop

# Set hostname
sudo hostnamectl set-hostname vm-control   # repeat per VM

# Set static IP (netplan)
ls /etc/netplan/          # the file name varies, e.g. 00-installer-config.yaml or 50-cloud-init.yaml
sudo vim /etc/netplan/<that-file>.yaml
```

Example netplan config:

```yaml
network:
  version: 2
  ethernets:
    enp0s3:   # adjust interface name
      dhcp4: no
      addresses:
        - 192.168.1.101/24
      routes:
        - to: default
          via: 192.168.1.1
      nameservers:
        addresses: [8.8.8.8, 1.1.1.1]
```

```bash
sudo netplan apply
```

**1.3 SSH key setup from laptop**

```bash
# On laptop
ssh-keygen -t ed25519 -C "homelab"  # if you don't have one
ssh-copy-id user@192.168.1.101
ssh-copy-id user@192.168.1.102
ssh-copy-id user@192.168.1.103
```

**1.4 Firewall basics (ufw)**

```bash
# On each VM
sudo ufw default deny incoming
sudo ufw default allow outgoing
sudo ufw allow 22/tcp    # SSH
sudo ufw allow from 192.168.1.0/24  # trust LAN
# k3s pod and service networks (default CIDRs); without these, pod-to-pod traffic can break
sudo ufw allow from 10.42.0.0/16
sudo ufw allow from 10.43.0.0/16
sudo ufw enable
```

(The k3s docs recommend turning ufw off entirely while you're learning, because a firewall blocking pod traffic is a very common cause of "mysterious" cluster problems. If you hit networking oddities later, `sudo ufw disable` is a quick way to rule it out.)

---

### Phase 2: Bootstrap k3s Cluster

**2.1 Install k3s server on vm-control**

```bash
# On vm-control
curl -sfL https://get.k3s.io | sh -
```

This installs k3s as a systemd service. Verify:

```bash
sudo k3s kubectl get nodes
sudo systemctl status k3s
```

**2.2 Get the join token**

```bash
# On vm-control
sudo cat /var/lib/rancher/k3s/server/node-token
# Example: K10abc...xyz::server:abc123
```

**2.3 Join worker nodes**

```bash
# On vm-worker-1 and vm-worker-2
curl -sfL https://get.k3s.io | K3S_URL=https://192.168.1.101:6443 K3S_TOKEN=<token-from-2.2> sh -
```

**2.4 Verify cluster**

```bash
# On vm-control
sudo k3s kubectl get nodes -o wide
# Should show 3 nodes, all Ready
```

**2.5 Configure kubectl on laptop**

```bash
# On vm-control, copy kubeconfig
sudo cat /etc/rancher/k3s/k3s.yaml

# On laptop, save it as a separate file so you don't overwrite any existing kubeconfig
mkdir -p ~/.kube
vim ~/.kube/homelab.yaml     # paste the contents, then change
                             # server: https://127.0.0.1:6443  ->  https://192.168.1.101:6443
chmod 600 ~/.kube/homelab.yaml

export KUBECONFIG=~/.kube/homelab.yaml   # add to your shell profile to make it permanent
kubectl get nodes
```

**2.6 Install Helm on laptop** (already done in prerequisites)

---

### Phase 3: Set Up GitOps with ArgoCD

**3.1 Install ArgoCD**

```bash
kubectl create namespace argocd
kubectl apply -n argocd --server-side --force-conflicts \
  -f https://raw.githubusercontent.com/argoproj/argo-cd/stable/manifests/install.yaml
```

`--server-side` avoids the "metadata.annotations: Too long" error that a plain `kubectl apply` hits on ArgoCD's large CRDs. For a reproducible setup, replace `stable` in the URL with a specific release tag (for example `v2.x.y`) once it works.

Wait for pods to be ready:

```bash
kubectl wait --for=condition=Ready pods --all -n argocd --timeout=300s
```

**3.2 Access ArgoCD UI**

```bash
# Port-forward for initial access
kubectl port-forward svc/argocd-server -n argocd 8080:443
```

Open `https://localhost:8080`. Get initial admin password:

```bash
kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath="{.data.password}" | base64 -d
```

Login with username `admin` and that password. Change it afterwards (`argocd account update-password`) and then delete the `argocd-initial-admin-secret` Secret.

**3.3 Install ArgoCD CLI and login**

```bash
argocd login localhost:8080 --username admin --password <password> --insecure
```

**3.4 Create a Git repository**

Create a repository called `homelab-gitops` on GitHub (private is fine; if you make it public later so recruiters can see it, first check it contains no secrets). Clone it on your laptop.

ArgoCD runs inside the cluster and clones the repo over HTTPS. A public repo needs no credentials. For a private repo, create a fine-grained personal access token with read-only **Contents** access to that one repository, then register it:

```bash
argocd repo add https://github.com/<your-user>/homelab-gitops.git \
  --username <your-user> --password <your-token>
```

(Container images can come from public registries like Docker Hub, or from GitHub's registry, `ghcr.io`, later. You don't need to run your own registry.)

---

### Phase 4: Deploy an App via GitOps

**4.1 Create app manifests**

In your `homelab-gitops` repo, create:

```
homelab-gitops/
├── apps/
│   └── sample-app/
│       ├── deployment.yaml
│       ├── service.yaml
│       └── ingress.yaml
└── argocd/
    └── sample-app.yaml    # ArgoCD Application CRD
```

**deployment.yaml:**

```yaml
apiVersion: apps/v1
kind: Deployment
metadata:
  name: sample-app
  namespace: default
spec:
  replicas: 2
  selector:
    matchLabels:
      app: sample-app
  template:
    metadata:
      labels:
        app: sample-app
    spec:
      containers:
        - name: sample-app
          image: nginx:1.25-alpine
          ports:
            - containerPort: 80
          resources:
            requests:
              cpu: 50m
              memory: 64Mi
            limits:
              cpu: 200m
              memory: 128Mi
          livenessProbe:
            httpGet:
              path: /
              port: 80
            initialDelaySeconds: 5
            periodSeconds: 10
          readinessProbe:
            httpGet:
              path: /
              port: 80
            initialDelaySeconds: 3
            periodSeconds: 5
```

**service.yaml:**

```yaml
apiVersion: v1
kind: Service
metadata:
  name: sample-app
spec:
  selector:
    app: sample-app
  ports:
    - port: 80
      targetPort: 80
```

**ingress.yaml:**

```yaml
apiVersion: networking.k8s.io/v1
kind: Ingress
metadata:
  name: sample-app
  annotations:
    traefik.ingress.kubernetes.io/router.entrypoints: web
spec:
  rules:
    - host: sample-app.local
      http:
        paths:
          - path: /
            pathType: Prefix
            backend:
              service:
                name: sample-app
                port:
                  number: 80
```

**argocd/sample-app.yaml (Application CRD):**

```yaml
apiVersion: argoproj.io/v1alpha1
kind: Application
metadata:
  name: sample-app
  namespace: argocd
spec:
  project: default
  source:
    repoURL: https://github.com/<your-user>/homelab-gitops.git   # replace <your-user>
    targetRevision: main
    path: apps/sample-app
  destination:
    server: https://kubernetes.default.svc
    namespace: default
  syncPolicy:
    automated:
      prune: true
      selfHeal: true
    syncOptions:
      - CreateNamespace=true
```

**4.2 Apply the Application CRD**

```bash
kubectl apply -f argocd/sample-app.yaml
```

**4.3 Verify**

```bash
argocd app get sample-app
argocd app sync sample-app
kubectl get pods,svc,ingress
```

Add `sample-app.local` to your laptop's `/etc/hosts` pointing to `192.168.1.101`, then open `http://sample-app.local`.

**4.4 Test the GitOps flow**

1. Change `replicas: 2` → `replicas: 3` in deployment.yaml.
2. Commit and push.
3. Watch ArgoCD detect the change and sync automatically.
4. Verify: `kubectl get pods` shows 3 pods.

---

### Phase 5: Operational Touches

**5.1 Namespaces**

Create `dev` and `prod` namespaces. Use Kustomize overlays or separate ArgoCD apps per environment.

**5.2 RBAC — read-only user**

```bash
# Create a ServiceAccount with view-only ClusterRole
kubectl create serviceaccount readonly-user
kubectl create clusterrolebinding readonly-binding \
  --clusterrole=view --serviceaccount=default:readonly-user

# Prove it works by impersonating the account
kubectl auth can-i get pods    --as=system:serviceaccount:default:readonly-user  # yes
kubectl auth can-i delete pods --as=system:serviceaccount:default:readonly-user  # no
```

Screenshot the yes/no output for your README. It shows you tested least privilege rather than just configured it.

**5.3 Bootstrap script**

Create a `Makefile` or `bootstrap.sh` that:
1. Installs k3s (server or agent based on role)
2. Installs ArgoCD
3. Applies the root ArgoCD Application (App of Apps pattern)

**5.4 App of Apps pattern (optional but impressive)**

Create a root Application that points to a folder of Application CRDs. ArgoCD then manages all your apps declaratively.

---

## 4. Troubleshooting

| Problem | Solution |
|---|---|
| Worker node won't join | Check firewall (6443/tcp), verify token, check `journalctl -u k3s-agent` |
| ArgoCD sync fails | Check repo URL accessibility from cluster; verify credentials (`argocd repo list`) |
| `kubectl apply` of ArgoCD fails with "Too long" annotation | Re-run with `--server-side --force-conflicts` |
| Pods can't reach each other / odd DNS failures | Check ufw rules for 10.42.0.0/16 and 10.43.0.0/16, or temporarily `sudo ufw disable` to test |
| Ingress 404 | Ensure Traefik is running; check Ingress resource events |
| Pods stuck Pending | Check node resources: `kubectl describe node` |
| kubectl from laptop fails | Verify kubeconfig server IP and port 6443 firewall |

---

## 5. CV Deliverables Checklist

- [ ] GitHub repo with clean structure and README
- [ ] Architecture diagram (draw.io or mermaid)
- [ ] Bootstrap script (`make bootstrap`)
- [ ] Screenshot/GIF of commit → sync → rollout
- [ ] "Production gaps" section in README
- [ ] Recorded 60–90s demo video (optional but high-impact)

---

## 6. "Production Gaps" (what to say in interviews)

- **HA control plane:** single server node; production would use 3+ control plane nodes with etcd
- **External secrets:** secrets in Git (even base64) aren't secure; Tier 2 addresses this
- **Backup/restore:** etcd snapshots, Velero for cluster backup
- **Monitoring:** no observability yet; add Prometheus + Grafana
- **Network policies:** no pod-to-pod traffic restrictions
- **TLS:** self-signed/local CA; production needs real certs (cert-manager + Let's Encrypt or internal CA)
- **Storage:** local-path provisioner; production needs networked storage (Longhorn, Ceph, or cloud PVs)

---

## 7. Resources

- k3s docs: https://docs.k3s.io
- ArgoCD docs: https://argo-cd.readthedocs.io
- Helm docs: https://helm.sh/docs
- Kustomize: https://kustomize.io
- Traefik: https://doc.traefik.io/traefik/