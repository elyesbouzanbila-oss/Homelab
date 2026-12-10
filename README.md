# Homelab

A Kubernetes homelab, built in five tiers on a single machine, as a portfolio
project. The point is the build itself: real cluster, real GitOps, and an honest
write-up of where it falls short of production.

**Project complete — 2026-12-10, three weeks after the first commit on 2026-12-02.**
Tiers 0–4 are built, deployed by ArgoCD from this repo, and documented below. This
README is the final sendoff; the build logs keep the full record, mistakes included.

## Status

| Tier | What it is | State |
|---|---|---|
| 0 | Debian 13 host, KVM/libvirt, `br0` bridge, three cloud-init VMs | done |
| 1 | 3-node k3s cluster + ArgoCD GitOps | done |
| 2 | HashiCorp Vault on the host + External Secrets Operator | done |
| 3 | Linkerd mTLS + Flagger canary/rollback | done |
| 4 | Self-hosted AI: Ollama on a GPU worker node + Open WebUI | done |

All five tiers are done, including Tier 4 Phase 10 (Vault/ESO secret for Open WebUI
and Linkerd injection on the `ai` namespace). The production gaps listed in each
build log are deliberate lab shortcuts, not unfinished work.

The cluster is four VMs on one Debian host:

| Node | IP | Role |
|---|---|---|
| `vm-control` | 192.168.1.101 | k3s server (4 GB RAM) |
| `vm-worker-1` | 192.168.1.102 | k3s agent (2.5 GB RAM) |
| `vm-worker-2` | 192.168.1.103 | k3s agent (2.5 GB RAM) |
| `vm-gpu` | 192.168.1.104 | k3s agent + GTX 1660 passthrough, 3 GB RAM (Tier 4) |

## Stack

- k3s `v1.37.3`, bundled Traefik ingress and metrics-server
- ArgoCD, syncing `master` with `selfHeal` and `prune` on
- Kustomize `base/` + `overlays/{dev,prod}` for the sample app
- A two-service FastAPI app (`web`, `api`) in `Demos/test-app`
- GitHub Actions building images to `ghcr.io`
- Vault `2.2.2` on the host (TLS, file storage) + External Secrets Operator in the cluster
- Linkerd `edge-26.12.1` (mTLS, Viz) + Flagger `1.45.0` canary with the `linkerd-smi` adaptor (Tier 3)
- NVIDIA device plugin, Ollama and Open WebUI on a GPU node (Tier 4)

Secrets now live in Vault, not in Git: ESO syncs them into per-environment Kubernetes Secrets
(`development` / `production`, separate Vault roles and policies), and a `vault kv put` reaches the
cluster in about a minute with no commit. What's still shortcut: single-node Vault with file
storage, manual unseal, a self-signed cert pinned to the host IP, and no pod restart on secret
change. Those are listed as "production gaps" in the build log rather than hidden.

## Tier 4: local AI

Tier 4 adds a GPU worker node to the cluster. The host's GTX 1660 (6 GB VRAM, PCI
`01:00.0`–`.3`) is passed through to `vm-gpu` (`.104`), which joins k3s with the label
`gpu=nvidia` and the taint `nvidia.com/gpu=present:NoSchedule`. From there it's all
ArgoCD: the NVIDIA RuntimeClass, the device plugin, Ollama, and Open WebUI. Ollama
requests `nvidia.com/gpu: 1`, so Kubernetes — not the host — schedules the model server
onto the GPU; Open WebUI fronts it at `ai.local` (port 8080 in the container, 80 on the
Service). Tier 4 Phase 10 then reused the earlier tiers for the AI stack: the WebUI secret
key comes from Vault (`secret/ai/webui`) through ESO, and Linkerd injection is on for the
`ai` namespace (the new WebUI pod runs with its proxy, 2/2). The one Phase 10 piece not
built is a Flagger canary of the front end — one GPU cannot run two Ollama pods, and the
UI has one PVC — and there are still no inference metrics (tokens/s, queue depth) beyond
what a chat reply and the mesh prove.

Because the host has 16 GB of RAM, `vm-worker-1` and `vm-worker-2` were shrunk from 4 GB
to 2.5 GB each so `vm-gpu` could be added at 3072 MiB, 3 vCPUs and a 40 GB disk — four VMs
at 12 GB total, no node deleted. The pre-setup work was VT-d in the BIOS plus
`intel_iommu=on iommu=pt` on the GRUB line (reboot 1), then blacklisting `nouveau` and
binding all four GPU functions to `vfio-pci` (reboot 2), then the NVIDIA driver and
container toolkit inside the VM. Passthrough worked, so the guide's fallback (driver on
the host, Ollama as a systemd service reached through a Service and Endpoints, which
would lose the GPU-scheduled-by-Kubernetes part) was not needed.

The guide is the spec: [`Setup/tier4-local-ai-gpu.md`](Setup/tier4-local-ai-gpu.md).
What was actually built, including the 22-minute image pull, the broken WebUI manifest
and the hosts-file miss, is in [`Docs/tier4/tier4-build-log.md`](Docs/tier4/tier4-build-log.md).
Known gaps it admits: one GPU with no sharing or HA, 6 GB of VRAM capping models at
roughly 3B–7B quantized, a GPU node with only 3 GiB of RAM, models pulled by hand into
a PVC, and no inference metrics (tokens/s, queue depth) beyond what Linkerd sees.

## Where things are

```
Setup/    the tier guides — the specification, read before changing anything
Docs/     build logs per tier, plus screenshots
Technologies/  one page per technology: what it does, why I used it, and its limits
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
- [`Docs/tier3/tier3-build-log.md`](Docs/tier3/tier3-build-log.md) — Linkerd mTLS, Flagger canary
- [`Docs/tier4/tier4-build-log.md`](Docs/tier4/tier4-build-log.md) — GPU passthrough, the NVIDIA device plugin, Ollama and Open WebUI

Each log records the environment, what was built in order, the mistakes that
came up and how they were fixed. The mistakes are left in on purpose.

`Configs/` holds the cloud-init per VM. The manifests live in `argocd/`, `Demos/` and
`stacks/` (lowercase on disk and in Git; `Stacks/` on this Windows machine is the same
folder). For the *why* behind each piece of the stack — what it does, why I picked it, and what it
cannot do — see [`Technologies/`](Technologies/README.md), one short page per technology.

`Scripts/` holds the bootstrap automation, indexed in
[`Scripts/README.md`](Scripts/README.md): VM creation (including the GPU VM), the k3s and
ArgoCD bootstrap, `vault-k8s-setup.sh` (the Vault ↔ Kubernetes auth setup) with the unseal
helper, the Linkerd bootstrap, and read-only `verify-tier3.sh` / `verify-tier4.sh` checks.

## What was built, in three weeks

- **Tier 0 — the host.** Debian 13 headless, KVM/libvirt, `br0` bridge, three cloud-init
  VMs on real LAN IPs, snapshots and autostart.
- **Tier 1 — GitOps.** k3s on three nodes, ArgoCD syncing `master` with `selfHeal` and
  `prune`, a two-service FastAPI app built by GitHub Actions to `ghcr.io`, and the GitOps
  loop proven: change replicas in Git, ArgoCD follows.
- **Tier 2 — secrets.** Vault `2.2.2` on the host (TLS, file storage, Shamir 3-of-5) and
  External Secrets Operator in the cluster. Secrets live in Vault, not Git; a
  `vault kv put` reaches the cluster in about a minute, and each environment reads only
  its own path.
- **Tier 3 — the mesh.** Linkerd `edge-26.12.1` mTLS and Viz, Flagger `1.45.0` canary with
  metric-driven rollback through the `linkerd-smi` adaptor, and adoption of the hand-built
  releases by ArgoCD.
- **Tier 4 — local AI.** A GTX 1660 passed through VFIO to a new `vm-gpu` node, the NVIDIA
  device plugin and RuntimeClass from Git, Ollama scheduling its GPU through Kubernetes,
  and Open WebUI at `ai.local`. Phase 10 closed the tier: the WebUI secret key comes from
  Vault through ESO, and the `ai` namespace is meshed (the new UI pod runs 2/2 with its
  proxy). One Phase 10 idea was deliberately not built — a Flagger canary of the front end,
  because one GPU cannot run two Ollama pods and the UI has one PVC.

## Final state

Four VMs on one 16 GB host: `vm-control` (4 GB), `vm-worker-1` and `vm-worker-2`
(2.5 GB each), and `vm-gpu` (3 GB, GTX 1660) — 12 GB assigned in total. ArgoCD owns
everything after the host itself; the cluster, the secrets, the mesh and the AI stack
all arrive from this repo.

The lab shortcuts stay in the write-up on purpose: manual Vault unseal, a self-signed
cert pinned to the host IP, plain HTTP ingress with hosts-file names, one GPU with no
sharing, and no inference metrics beyond what a chat reply and the mesh prove. They are
the interview material, not hidden.

Read the build logs in `Docs/` for the full story, in order, with the mistakes left in.
That is the project.
