# Scripts

Bootstrap and check helpers. They are not a replacement for the guides in
`Setup/`: the guides explain why each step exists, these run the steps again
without retyping them.

Rules that apply to every script here:

- POSIX bash, `set -euo pipefail`, idempotent — run them twice and nothing breaks.
- No secret in a file, an argument, the history or the log. Where a secret is
  needed (a k3s node token, a Vault unseal share) the script prompts and reads
  it without echo.
- Nothing here destroys data. No `virsh undefine`, no `kubectl delete`, no
  `helm uninstall`. Domain and disk creation are the only state-changing steps,
  and they refuse to run when the target already exists.

| Script | Tier | Run on | What it does |
|---|---|---|---|
| `create-vms.sh` | 0 | host | Creates `vm-control`, `vm-worker-1`, `vm-worker-2` from the Ubuntu cloud image, then takes `clean-os` snapshots |
| `bootstrap-tier1.sh` | 1 | workstation | Installs k3s on the three nodes, writes the kubeconfig, installs ArgoCD, applies `argocd/root.yaml` |
| `vault-install.sh` | 2 | host | Adds the HashiCorp apt repository and installs Vault as a systemd service. Never runs `init` |
| `vault-unseal.sh` | 2 | host | Prompts for the Shamir shares and unseals Vault after a reboot |
| `vault-k8s-setup.sh` | 2 | host | KV v2 engine, `vault-auth` service account, Kubernetes auth, the two test-app policies and roles |
| `bootstrap-tier3.sh` | 3 | workstation | Linkerd CRDs, control plane and Viz; meshes `development`, `demo`, `split` |
| `verify-tier3.sh` | 3 | workstation | Read-only: `linkerd check`, viz check, injection per namespace, mTLS edges, traffic, canary state |
| `create-vm-gpu.sh` | 4 | host | Creates `vm-gpu` with the GTX 1660 passed through (3072 MiB, 3 vCPU, 40 GB, `.104`) |
| `gpu-node-setup.sh` | 4 | inside `vm-gpu` | Installs `nvidia-container-toolkit` and joins the node to k3s |
| `verify-tier4.sh` | 4 | workstation | Read-only: node GPU capacity, device plugin, the `ai` pods and their placement, models, Ingress, `ai.local` |
| `vault-ai-setup.sh` | 4 | workstation | Phase 10: Vault policy and role `ai-webui` for the `ai` namespace (reads only `secret/data/ai/webui`). The secret value itself is set by hand on the host and never printed |

## Order

```
host:         create-vms.sh                      (Tier 0)
workstation:  bootstrap-tier1.sh                 (Tier 1)
host:         vault-install.sh                   (Tier 2)
              vault operator init                (by hand — it prints the shares)
              vault-unseal.sh
              vault-k8s-setup.sh
workstation:  bootstrap-tier3.sh                 (Tier 3)
              verify-tier3.sh
host:         create-vm-gpu.sh                   (Tier 4)
vm-gpu:       gpu-node-setup.sh
workstation:  verify-tier4.sh
              vault-ai-setup.sh                  (Phase 10; the secret value is set
                                                  by hand on the host first)
```

ArgoCD owns everything under `argocd/` and the manifests in `stacks/` and
`Demos/`. Commit a manifest change, do not patch the live cluster: `selfHeal`
reverts drift. That is why no script here installs Flagger, podinfo, Ollama or
Open WebUI — those arrive from Git.

## Common settings

| Variable | Default | Used by |
|---|---|---|
| `VM_CONFIG_DIR` | `$HOME/vm-config` | `create-vms.sh`, `create-vm-gpu.sh` |
| `IMAGE_DIR` | `/var/lib/libvirt/images` | both VM scripts |
| `VAULT_ADDR` | `https://192.168.1.124:8200` | `vault-unseal.sh`, `vault-ai-setup.sh` |
| `VAULT_CACERT` | `$HOME/vault-ca.crt` | `vault-ai-setup.sh` (copy of the public cert; the host's `/opt/vault/tls/tls.crt` is root-only) |
| `SHARES` | `3` | `vault-unseal.sh` |
| `NAMESPACES` | `development demo split` | `bootstrap-tier3.sh` |
| `MEMORY` / `VCPUS` / `DISK_SIZE` | `3072` / `3` / `40G` | `create-vm-gpu.sh` |
| `GPU_PREFIX` | `pci_0000_01_00_` | `create-vm-gpu.sh` |

`LIBVIRT_DEFAULT_URI=qemu:///system` should be exported on the host (it is in
`~/.bashrc` from Tier 0), or every `virsh` call in the VM scripts needs
`--connect qemu:///system`.
