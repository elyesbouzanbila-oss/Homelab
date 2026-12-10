# Technologies

One page per technology I used in this homelab: what it is, why I picked it, how it is set
up here, and what it does not do. Versions are the ones that actually run in the cluster,
not the ones a guide suggested.

The pages follow the order the tiers built them. Each page is short on purpose: these are
notes to explain a choice in an interview, not a replacement for the guides in `Setup/` or
the build logs in `Docs/`.

## The stack, bottom to top

| Layer | Technology | Tier | Version in this lab |
|---|---|---|---|
| Hardware | Intel VT-d / VFIO passthrough | 4 | GTX 1660 01:00.0–.3 → `vfio-pci` |
| Host | Debian 13 + KVM/libvirt, `br0` bridge | 0 | Debian 13 (headless) |
| Guests | Ubuntu 24.04 cloud images + cloud-init | 0 | noble-server-cloudimg-amd64 |
| Orchestration | k3s | 1 | `v1.37.3+k3s1` |
| GitOps | ArgoCD | 1 | `master`, `selfHeal` + `prune` |
| Packaging | Helm + Kustomize | 1, 3 | app-of-apps roots, `base/`+`overlays/` |
| Secrets | HashiCorp Vault | 2 | `2.2.2`, native systemd on the host |
| Secrets | External Secrets Operator | 2 | syncs Vault KV into Kubernetes Secrets |
| Ingress | Traefik | 1 | v3.7.19, bundled with k3s |
| Service mesh | Linkerd | 3 | `edge-26.12.1`, CLI and control plane matched |
| Routing API | Gateway API + SMI adaptor | 3 | `gateway-api-crd` 1.7.1, `linkerd-smi` 1.0.4 |
| Delivery | Flagger | 3 | chart `1.45.0`, load tester `0.39.0` |
| GPU | NVIDIA driver + container toolkit | 4 | driver `620.73.04`, CUDA UMD 13.5 |
| GPU | NVIDIA device plugin + RuntimeClass | 4 | chart `0.20.2`, `nvidia` handler |
| AI runtime | Ollama | 4 | `ollama/ollama:0.40.21` |
| AI front end | Open WebUI | 4 | `ghcr.io/open-webui/open-webui:v0.14.0-slim` |
| Demo apps | FastAPI (test-app) + podinfo | 1, 3 | Python 3.12, images on `ghcr.io` |

## The pages

- [Debian host, KVM/libvirt and cloud-init](host-virtualization.md) — one machine runs four VMs
- [k3s](k3s.md) — a full Kubernetes API server in one small binary
- [ArgoCD](argocd.md) — Git is the source of truth, ArgoCD closes the loop
- [Helm and Kustomize](helm-kustomize.md) — charts for vendors, overlays for environments
- [HashiCorp Vault](vault.md) — secrets live outside Git
- [External Secrets Operator](external-secrets-operator.md) — Vault secrets become Kubernetes Secrets
- [Traefik](traefik.md) — the only door in, plain HTTP
- [Linkerd](linkerd.md) — mTLS between pods, without touching the code
- [Gateway API and the SMI adaptor](gateway-api.md) — how Flagger shifts traffic
- [Flagger](flagger.md) — automated canary and rollback
- [GPU passthrough, driver and container toolkit](gpu-passthrough.md) — VFIO, then the toolkit
- [NVIDIA device plugin](nvidia-device-plugin.md) — how Kubernetes learns about the GPU
- [Ollama](ollama.md) — runs the model on the GPU, serves a small HTTP API
- [Open WebUI](open-webui.md) — the chat front end on port 8080
- [Demo applications](demo-apps.md) — the two-service test app and podinfo

## The honest limits

These are not a hidden detail of the notes; they are part of why each technology was
chosen, and the build logs carry them in full.

- **Single machine.** Everything runs on one Debian host. A power cut is a cluster outage.
- **Single control plane.** `vm-control` runs at about 62% memory and is the tightest node.
- **Manual unseal.** Vault re-seals on reboot; three shares are typed in by hand.
- **Plain HTTP everywhere**, with names that only the laptop's hosts file resolves.
- **One GPU, no queue.** A second GPU workload waits, and the whole AI tier sits on one VM.
- **Edge release of Linkerd**, not stable, because the CLI and control plane had to match.

Versions, exact commands and failures are in the [build logs](../Docs/) and the
[guides](../Setup/). This folder answers one question only: what was used, and why.
