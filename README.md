# Homelab

A Kubernetes homelab, built in four tiers on a single machine, as a portfolio
project. The point is the build itself: real cluster, real GitOps, and an honest
write-up of where it falls short of production.

## Status

| Tier | What it is | State |
|---|---|---|
| 0 | Debian 13 host, KVM/libvirt, `br0` bridge, three cloud-init VMs | done |
| 1 | 3-node k3s cluster + ArgoCD GitOps | done |
| 2 | HashiCorp Vault on the host + External Secrets Operator | planned |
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

Secrets are deliberately *not* solved yet — Tier 2 does that. Everything here
runs over plain HTTP with a self-signed path, single control plane, manual
unseal. Those shortcuts are listed as "production gaps" in each build log
rather than hidden.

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

Each log records the environment, what was built in order, the mistakes that
came up and how they were fixed. The mistakes are left in on purpose.

`Configs/`, `Scripts/` and `Stacks/` are still partly empty — the build so far
lives in the guides and in `Demos/`.
