# Homelab

A Kubernetes homelab, built in five tiers on a single machine, as a portfolio
project. The point is the build itself: real cluster, real GitOps, and an honest
write-up of where it falls short of production.

## Status

| Tier | What it is | State |
|---|---|---|
| 0 | Debian 13 host, KVM/libvirt, `br0` bridge, three cloud-init VMs | done |
| 1 | 3-node k3s cluster + ArgoCD GitOps | done |
| 2 | HashiCorp Vault on the host + External Secrets Operator | done |
| 3 | Linkerd mTLS + Flagger canary/rollback | done |
| 4 | Self-hosted AI: Ollama on a GPU worker node + Open WebUI | in progress |

The cluster is three VMs on one Debian host, with a fourth GPU node planned for Tier 4:

| Node | IP | Role |
|---|---|---|
| `vm-control` | 192.168.1.101 | k3s server |
| `vm-worker-1` | 192.168.1.102 | k3s agent |
| `vm-worker-2` | 192.168.1.103 | k3s agent (replaced by `vm-gpu` in Tier 4) |
| `vm-gpu` | 192.168.1.104 | k3s agent + GTX 1660 passthrough (Tier 4, not built yet) |

## Stack

- k3s `v1.37.3`, bundled Traefik ingress and metrics-server
- ArgoCD, syncing `master` with `selfHeal` and `prune` on
- Kustomize `base/` + `overlays/{dev,prod}` for the sample app
- A two-service FastAPI app (`web`, `api`) in `Demos/test-app`
- GitHub Actions building images to `ghcr.io`
- Vault `2.2.2` on the host (TLS, file storage) + External Secrets Operator in the cluster
- NVIDIA device plugin, Ollama and Open WebUI on a GPU node (Tier 4)

Secrets now live in Vault, not in Git: ESO syncs them into per-environment Kubernetes Secrets
(`development` / `production`, separate Vault roles and policies), and a `vault kv put` reaches the
cluster in about a minute with no commit. What's still shortcut: single-node Vault with file
storage, manual unseal, a self-signed cert pinned to the host IP, and no pod restart on secret
change. Those are listed as "production gaps" in the build log rather than hidden.

## Tier 4: local AI

Tier 4 adds a GPU worker node to the cluster. The host's GTX 1660 (6 GB, PCI `01:00.0`,
IOMMU currently off) is passed through to a new `vm-gpu` VM (`.104`), which joins k3s
with the label `gpu=nvidia` and the taint `nvidia.com/gpu=present:NoSchedule`. From
there it's all ArgoCD: the NVIDIA device plugin, Ollama, and Open WebUI. Ollama
requests `nvidia.com/gpu: 1`, so Kubernetes — not the host — schedules the model
server onto the GPU; Open WebUI fronts it at `ai.local`. The tier reuses the earlier
ones on purpose: Vault/ESO for the WebUI secret key, Linkerd for inference request
rate, latency and success rate, and Flagger as an optional canary of the front end.

Because the host has 16 GB of RAM, one of the three 4 GB VMs is replaced rather than
added — `vm-worker-2` goes away and `vm-gpu` gets 6 GB, 3 vCPUs and a 40 GB disk. The
work is IOMMU in the BIOS and GRUB (one required reboot), the NVIDIA driver and
container toolkit inside the VM, then the k3s agent. If passthrough can't be made to
work, the documented fallback is the driver on the host with Ollama as a systemd
service reached through a Service and Endpoints — which loses the GPU-scheduled-by-
Kubernetes part, and the README has to say so.

The guide is written but not yet run, so it is a plan, not a build log:
[`Setup/tier4-local-ai-gpu.md`](Setup/tier4-local-ai-gpu.md). Known gaps it already
admits: one GPU with no sharing or HA, 6 GB of VRAM capping models at roughly 3B–7B
quantized, models pulled by hand into a PVC, and no inference metrics (tokens/s,
queue depth) beyond what Linkerd sees.

## Where things are

```
Setup/    the tier guides — the specification, read before changing anything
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
