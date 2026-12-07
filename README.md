# Homelab

A Kubernetes homelab, built in four tiers on a single machine, as a portfolio
project. The point is the build itself: real cluster, real GitOps, and an honest
write-up of where it falls short of production.

## Status

| Tier | What it is | State |
|---|---|---|
| 0 | Debian 13 host, KVM/libvirt, `br0` bridge, three cloud-init VMs | done |
| 1 | 3-node k3s cluster + ArgoCD GitOps | done |
| 2 | HashiCorp Vault on the host + External Secrets Operator | done |
| 3 | Linkerd mTLS + Flagger canary/rollback | planned |

The cluster is three VMs on one Debian host:

| Node | IP | Role |
|---|---|---|
| `vm-control` | 192.168.1.101 | k3s server |
| `vm-worker-1` | 192.168.1.102 | k3s agent |
| `vm-worker-2` | 192.168.1.103 | k3s agent |

## Stack

- k3s `v1.37.3`, bundled Traefik ingress and metrics-server
- ArgoCD, syncing `master` with `selfHeal` and `prune` on
- Kustomize `base/` + `overlays/{dev,prod}` for the sample app
- A two-service FastAPI app (`web`, `api`) in `Demos/test-app`
- GitHub Actions building images to `ghcr.io`
- Vault `2.2.2` on the host (TLS, file storage) + External Secrets Operator in the cluster

Secrets now live in Vault, not in Git: ESO syncs them into per-environment Kubernetes Secrets
(`development` / `production`, separate Vault roles and policies), and a `vault kv put` reaches the
cluster in about a minute with no commit. What's still shortcut: single-node Vault with file
storage, manual unseal, a self-signed cert pinned to the host IP, and no pod restart on secret
change. Those are listed as "production gaps" in the build log rather than hidden.

## Where things are

```
Setup/    the four tier guides — the specification, read before changing anything
Docs/     build logs per tier, plus screenshots
Configs/  host, VM and cloud-init configuration
Scripts/  bootstrap and automation
Stacks/   Kubernetes / Helm / ArgoCD manifests
Demos/    sample applications
argocd/   ArgoCD Application manifests
```

Most of the value is in `Docs/`:

- [`Docs/tier0/tier0-build-log.md`](Docs/tier0/tier0-build-log.md)
- [`Docs/tier1/tier1-build-log.md`](Docs/tier1/tier1-build-log.md)
- [`Docs/tier2/tier2-build-log.md`](Docs/tier2/tier2-build-log.md) — Vault + ESO, including the secret-rotation and prod scale-up demos

Each log records the environment, what was built in order, the mistakes that
came up and how they were fixed. The mistakes are left in on purpose.

`Configs/` and `Stacks/` are still partly empty — the manifests live in `argocd/` and `Demos/`,
and the build so far lives in the guides. `Scripts/` holds the bootstrap automation, including
`vault-k8s-setup.sh` (the Vault ↔ Kubernetes auth setup that Tier 2 runs with bash).
