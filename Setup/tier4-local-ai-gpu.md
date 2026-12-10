# Tier 4: Local AI on Kubernetes (GPU worker node)

Follow top to bottom. Each step has an **Expected** line; if you don't get it, stop and check Troubleshooting (section 12) before going on.
Draft written 2026-12-08, not yet run. Everything here is a plan built from what the lab looked like at that point.

> **Assumptions I could not check.** Adjust these if reality differs:
> - VM names `vm-control`, `vm-worker-1`, `vm-worker-2`, IPs `.101`, `.102`, `.103`, host `.124`.
> - Your VM bootstrap command (the `virt-install` one, recorded in `tier0-build-log.md`) is the template for the new VM. Copy it and change only what this guide says.
> - Chart and image versions are not pinned here (I couldn't verify current ones). After the first successful run, pin what you got.
> - Commands touching the NVIDIA toolkit, device plugin chart values and k3s runtime detection come from memory of the upstream docs; check them against the current docs if a step misbehaves.

---

## 1. Goal and design

A GPU worker node in the k3s cluster. The GTX 1660 (6 GB VRAM) on the host is passed through to a VM (`vm-gpu`), which joins k3s. Ollama runs as a Deployment that **requests the GPU through Kubernetes** (`nvidia.com/gpu: 1`); Open WebUI is the chat front end. Everything after the node itself is deployed through ArgoCD.

```
Debian host (192.168.1.124)   GTX 1660 -> VFIO -> vm-gpu
├── vm-control   (k3s server)
├── vm-worker-1  (k3s agent)
└── vm-gpu       (k3s agent, label gpu=nvidia, taint nvidia.com/gpu=present:NoSchedule)
        └── ns ai:  ollama (GPU)  <--  open-webui (ingress ai.local)
```

Reuse of the earlier tiers (this is the portfolio point): ArgoCD (GitOps), Vault/ESO (WebUI secret key), Linkerd (inference latency and success rate), optionally Flagger (canary a model or prompt change).

**Model sizing for 6 GB VRAM:** a 3B model at 4-bit uses about 2 GB, a 7B at 4-bit about 4.5 GB plus context. Start with a 3B model, then try a 7B. 8B models are tight.

## 2. Reboot budget and prerequisites

Plan: **reboot 1** (IOMMU) is required; **reboot 2** only if the GPU won't bind. After **every** host reboot: unseal Vault (`vault operator unseal` x3), check `virsh list --all`, `kubectl get nodes`.

- [ ] BIOS: VT-d available (you checked the board and CPU support it)
- [ ] Secure Boot disabled (confirmed: `SecureBoot disabled`)
- [ ] Vault unsealed, cluster healthy (`kubectl get nodes`, `kubectl get pods -A | grep -v Running`)
- [ ] Snapshots of all three VMs taken in `shutoff` state before changing RAM or removing a VM (section 4)
- [ ] Findings from 2026-12-08: GPU is `01:00.0` (GTX 1660, TU116) with functions `.1` (audio), `.2` (USB), `.3` (UCSI), behind the CPU PCIe port `00:01.0`. IOMMU was **off** (no `DMAR` lines, no `intel_iommu` option)

## 3. Host: enable the IOMMU (reboot 1)

1. BIOS: enable **VT-d** (usually *Advanced > System Agent (SA) Configuration > VT-d*). Leave Secure Boot off.
2. Kernel option (host, bash):
   ```bash
   sudo nano /etc/default/grub
   # GRUB_CMDLINE_LINUX_DEFAULT="quiet intel_iommu=on iommu=pt"
   sudo update-grub
   sudo reboot
   ```
3. After the reboot (SSH may take a few minutes, because libvirt shuts the VMs down first):
   ```bash
   sudo dmesg | grep -i -e DMAR -e IOMMU | head
   ls /sys/bus/pci/devices/0000:01:00.0/iommu_group/devices/
   ```
   **Expected:** `DMAR: IOMMU enabled` in the first; only `0000:01:00.0` to `.3` (the `00:01.0` bridge may also appear) in the second.
   **Stop and ask if** unrelated devices share the group.
4. Unseal Vault, check VMs and nodes.

- [ ] IOMMU on, GPU group clean

## 4. Decide the RAM split (host has 16 GB)

Current: three VMs of about 4 GB each, plus the host and Vault. `vm-gpu` needs about **6 GB** (the driver, containerd, and Ollama's model loading). That doesn't fit next to three 4 GB VMs.

Check how much the nodes actually use:

```fish
kubectl top nodes
```

Options:

| Option | Result | Notes |
|---|---|---|
| A. Replace `vm-worker-2` with `vm-gpu` | control 4 GB + worker-1 4 GB + gpu 6 GB = 14 GB | Simplest. Two nodes run the apps, so dev/prod must fit on `vm-worker-1` and control. |
| B. Shrink existing VMs to 3 GB | 3+3+3+6 = 15 GB | Too tight with the host and Vault. Avoid. |

To free memory when not demoing, scale the heavy extras down (`linkerd viz` Prometheus is the big one).

**If Option A:**
```fish
kubectl drain vm-worker-2 --ignore-daemonsets --delete-emptydir-data
kubectl delete node vm-worker-2
```
```bash
virsh shutdown vm-worker-2        # wait for "shut off"
virsh undefine vm-worker-2 --snapshots-metadata
# keep its disk file for now; delete it only after vm-gpu works
```

- [ ] RAM plan chosen and applied; apps rescheduled and Running (`kubectl get pods -A -o wide`)

## 5. Create `vm-gpu` with the GPU passed through

Copy your worker's cloud-init files and bootstrap command, then change:

- name `vm-gpu`, IP `192.168.1.104` (set it in `network-config-vm-gpu`, reserve it in the router), hostname `vm-gpu` in `meta-data-vm-gpu`
- RAM `6144`, vCPUs `3`, disk **40 GB** (CUDA stack + models)
- machine/firmware: `--machine q35 --boot uefi`, and `--cpu host-passthrough`
- add all four GPU functions:

```bash
--host-device pci_0000_01_00_0 \
--host-device pci_0000_01_00_1 \
--host-device pci_0000_01_00_2 \
--host-device pci_0000_01_00_3 \
```

Check the exact node names first:

```bash
virsh nodedev-list | grep pci_0000_01
```

Then verify from inside the VM (ssh from the laptop, as for the others):

```bash
lspci -nn | grep -i nvidia
```

**Expected:** the four NVIDIA devices are listed inside the VM.
If the VM won't start with "device busy" or the GPU is stuck on `nouveau`, see Troubleshooting.

Firewall (same as your other VMs):
```bash
sudo ufw default deny incoming && sudo ufw default allow outgoing
sudo ufw allow 22/tcp
sudo ufw allow from 192.168.1.0/24
sudo ufw allow from 10.42.0.0/16 && sudo ufw allow from 10.43.0.0/16
sudo ufw enable
```

- [ ] `vm-gpu` boots, sees the GPU, firewall set, snapshot `clean-os` taken (shut off)

## 6. NVIDIA driver in the VM

```bash
sudo apt update
ubuntu-drivers devices            # note the recommended server driver
sudo ubuntu-drivers install       # or: sudo apt install <recommended nvidia-driver-XXX-server>
sudo reboot
nvidia-smi
```

**Expected:** `nvidia-smi` prints a table with `GeForce GTX 1660` and 6144 MiB.

- [ ] `nvidia-smi` works inside the VM

## 7. Join the VM to k3s as a GPU node

Get the token on `vm-control` (`sudo cat /var/lib/rancher/k3s/server/node-token`), then on `vm-gpu`. **Install the NVIDIA container toolkit first**, so k3s detects it when the agent starts.

```bash
# NVIDIA container toolkit (follow NVIDIA's apt repo instructions for Debian/Ubuntu)
sudo apt install -y nvidia-container-toolkit
```

```bash
curl -sfL https://get.k3s.io | \
  INSTALL_K3S_EXEC="agent --node-label gpu=nvidia --node-taint nvidia.com/gpu=present:NoSchedule" \
  K3S_URL=https://192.168.1.101:6443 K3S_TOKEN=<token> sh -
```

(Paste the token only in your terminal, never in Git or chats.)

Verify:
```fish
kubectl get nodes -o wide                                   # vm-gpu Ready
kubectl get node vm-gpu --show-labels | grep gpu=nvidia
```
```bash
# on vm-gpu: k3s should have written an nvidia runtime into its containerd config
sudo grep -i nvidia /var/lib/rancher/k3s/agent/etc/containerd/config.toml
```

If the grep prints nothing, restart the agent (`sudo systemctl restart k3s-agent`) and look again.

**RuntimeClass** (cluster-wide, goes in Git, e.g. `Stacks/ai/runtimeclass.yaml`):
```yaml
apiVersion: node.k8s.io/v1
kind: RuntimeClass
metadata:
  name: nvidia
handler: nvidia
```

- [ ] `vm-gpu` Ready with the label and taint; nvidia runtime present

## 8. NVIDIA device plugin (ArgoCD, Helm)

`argocd/nvidia-device-plugin.yaml`:
```yaml
apiVersion: argoproj.io/v1alpha1
kind: Application
metadata:
  name: nvidia-device-plugin
  namespace: argocd
spec:
  project: default
  source:
    repoURL: https://nvidia.github.io/k8s-device-plugin
    chart: nvidia-device-plugin
    targetRevision: "*"          # pin to the resolved version after the first sync
    helm:
      values: |
        runtimeClassName: nvidia
        affinity: null           # drop the chart's default NFD-label affinity
        nodeSelector:
          gpu: nvidia
        tolerations:
          - key: nvidia.com/gpu
            operator: Exists
            effect: NoSchedule
  destination:
    server: https://kubernetes.default.svc
    namespace: nvidia-device-plugin
  syncPolicy:
    automated: {prune: true, selfHeal: true}
    syncOptions: [CreateNamespace=true]
```

Verify:
```fish
kubectl get pods -n nvidia-device-plugin -o wide              # one pod on vm-gpu
kubectl describe node vm-gpu | grep -A2 'nvidia.com/gpu'     # Capacity/Allocatable: nvidia.com/gpu: 1
```

GPU smoke test (throwaway, not for Git):
```fish
kubectl run gpu-test --rm -it --restart=Never --image=ubuntu:24.04 \
  --overrides='{"spec":{"runtimeClassName":"nvidia","nodeSelector":{"gpu":"nvidia"},"tolerations":[{"key":"nvidia.com/gpu","operator":"Exists"}],"containers":[{"name":"gpu-test","image":"ubuntu:24.04","command":["nvidia-smi"],"resources":{"limits":{"nvidia.com/gpu":1}},"env":[{"name":"NVIDIA_DRIVER_CAPABILITIES","value":"utility"}]}]}}'
```

**Expected:** the `nvidia-smi` table printed from inside the pod.

- [ ] `nvidia.com/gpu: 1` on the node; the test pod sees the GPU

## 9. Deploy Ollama and Open WebUI (GitOps)

Create `Stacks/ai/` (adjust if you keep apps elsewhere) with these files, plus `argocd/ai.yaml` pointing at that folder (copy `argocd/test-app-dev.yaml`, change `name: ai`, `path: Stacks/ai`, `namespace: ai`).

`Stacks/ai/ollama.yaml`:
```yaml
apiVersion: v1
kind: PersistentVolumeClaim
metadata: {name: ollama-models, namespace: ai}
spec:
  accessModes: [ReadWriteOnce]
  resources: {requests: {storage: 20Gi}}
---
apiVersion: apps/v1
kind: Deployment
metadata: {name: ollama, namespace: ai, labels: {app: ollama}}
spec:
  replicas: 1
  strategy: {type: Recreate}          # one GPU, so no overlap during updates
  selector: {matchLabels: {app: ollama}}
  template:
    metadata: {labels: {app: ollama}}
    spec:
      runtimeClassName: nvidia
      nodeSelector: {gpu: nvidia}
      tolerations:
        - {key: nvidia.com/gpu, operator: Exists, effect: NoSchedule}
      containers:
        - name: ollama
          image: ollama/ollama:latest     # pin to a specific version after it works
          ports: [{name: http, containerPort: 11434}]
          volumeMounts: [{name: models, mountPath: /root/.ollama}]
          resources:
            limits: {nvidia.com/gpu: 1, memory: 4Gi}
            requests: {cpu: 500m, memory: 2Gi}
          readinessProbe: {httpGet: {path: /, port: http}, initialDelaySeconds: 5}
      volumes:
        - name: models
          persistentVolumeClaim: {claimName: ollama-models}
---
apiVersion: v1
kind: Service
metadata: {name: ollama, namespace: ai}
spec:
  selector: {app: ollama}
  ports: [{name: http, port: 11434, targetPort: http}]
```

`Stacks/ai/open-webui.yaml`:
```yaml
apiVersion: v1
kind: PersistentVolumeClaim
metadata: {name: open-webui-data, namespace: ai}
spec:
  accessModes: [ReadWriteOnce]
  resources: {requests: {storage: 2Gi}}
---
apiVersion: apps/v1
kind: Deployment
metadata: {name: open-webui, namespace: ai, labels: {app: open-webui}}
spec:
  replicas: 1
  selector: {matchLabels: {app: open-webui}}
  template:
    metadata: {labels: {app: open-webui}}
    spec:
      containers:
        - name: open-webui
          image: ghcr.io/open-webui/open-webui:main    # pin after it works
          ports: [{name: http, containerPort: 8080}]
          env:
            - {name: OLLAMA_BASE_URL, value: "http://ollama:11434"}
          volumeMounts: [{name: data, mountPath: /app/backend/data}]
          resources:
            requests: {cpu: 100m, memory: 512Mi}
            limits: {memory: 1Gi}
      volumes:
        - name: data
          persistentVolumeClaim: {claimName: open-webui-data}
---
apiVersion: v1
kind: Service
metadata: {name: open-webui, namespace: ai}
spec:
  selector: {app: open-webui}
  ports: [{name: http, port: 80, targetPort: http}]
---
apiVersion: networking.k8s.io/v1
kind: Ingress
metadata:
  name: open-webui
  namespace: ai
  annotations: {traefik.ingress.kubernetes.io/router.entrypoints: web}
spec:
  rules:
    - host: ai.local
      http:
        paths:
          - {path: /, pathType: Prefix, backend: {service: {name: open-webui, port: {number: 80}}}}
```

(`ai.local` also needs adding to the Windows hosts file, pointing at `192.168.1.101`, like the test-app names.)

Pull a model and test:
```fish
kubectl exec -n ai deploy/ollama -- ollama pull llama3.2:3b     # a small model first
kubectl exec -n ai deploy/ollama -- ollama run llama3.2:3b "Say hello in one sentence."
```
While it generates, on `vm-gpu` run `nvidia-smi`: GPU utilisation and memory use should rise.

**Expected:** a reply in a few seconds, and GPU memory in use. Then open `http://ai.local`, create the first account (that user becomes admin), and chat.

- [ ] Ollama runs on the GPU node; a model answers; WebUI reachable

## 10. Tie it to the earlier tiers (optional but strong)

1. **Vault + ESO:** store Open WebUI's secret key in Vault (`secret/ai/webui`), create a `SecretStore`/`ExternalSecret` in `ai` (same pattern as test-app, with a new policy and a role bound to `eso-vault` in `ai`), and set `WEBUI_SECRET_KEY` from the Secret.
2. **Linkerd:** annotate the `ai` namespace through `managedNamespaceMetadata` (`linkerd.io/inject: enabled`), restart, and use `linkerd viz stat deploy -n ai` for request rate, latency and success rate of inference calls.
3. **Flagger (stretch):** canary a model or config change on Open WebUI/ollama. Only one GPU exists, so a canary of Ollama itself can't run two copies; canary the front end or a prompt/config instead.

## 11. Verification checklist and README material

- [ ] `nvidia-smi` on `vm-gpu`, node shows `nvidia.com/gpu: 1`
- [ ] ArgoCD shows `nvidia-device-plugin` and `ai` Healthy and Synced
- [ ] Chat works through `ai.local`
- [ ] A reboot test: host reboot, unseal Vault, VMs and the GPU node come back, Ollama returns (models persist on the PVC)
- Screenshots to capture (`Docs/pictures/`): `tier4-nvidia-smi-vm.png`, `tier4-node-gpu-capacity.png`, `tier4-argocd-ai.png`, `tier4-chat.png`, `tier4-gpu-under-load.png` (`nvidia-smi` while generating)

## 12. Troubleshooting

| Symptom | Likely cause | Fix |
|---|---|---|
| VM won't start: device busy / cannot bind | `nouveau` (or another driver) holds the card | `echo "blacklist nouveau" \| sudo tee /etc/modprobe.d/blacklist-nouveau.conf`, `sudo update-initramfs -u`, reboot 2 |
| IOMMU group contains other devices | Board groups the slot with other devices | Stop. Use the fallback (below) |
| No `DMAR` lines after reboot 1 | VT-d off in the BIOS, or option missing | Re-check the BIOS; if no option exists, use the fallback |
| `nvidia-smi` in the VM: no devices | Driver mismatch or GPU not bound | `dmesg \| grep -i nvidia`, reinstall the recommended driver, check `lspci` shows the card |
| No nvidia runtime in k3s containerd config | Toolkit installed after k3s started | Restart `k3s-agent`; if still missing, reinstall the toolkit and restart |
| Device plugin pod `Pending` | Taint/affinity mismatch | Check `tolerations`, `nodeSelector` and `affinity: null` in the values |
| Ollama pod `Pending`, "insufficient nvidia.com/gpu" | Plugin not running, or a second pod holds the GPU | `kubectl describe node vm-gpu`; check only one Ollama pod runs (`strategy: Recreate`) |
| Ollama runs on CPU, slow | Runtime class or GPU limit missing | Check `runtimeClassName: nvidia` and `nvidia.com/gpu: 1`; look at the Ollama logs for "GPU" |
| Model fails to load: out of memory | Model plus context bigger than 6 GB VRAM | Use a smaller or more heavily quantized model, or reduce the context length |
| Host stalls or swaps | RAM overcommitted | Re-check section 4; scale down `linkerd-viz` when not demoing |

**Fallback (Option 1): driver on the host, no passthrough.** If passthrough is impossible, undo the VFIO/VM work, install the NVIDIA driver from Debian's non-free repository on the host, and run Ollama as a systemd service on the host. In the cluster, reach it through a Service and Endpoints pointing at `192.168.1.124:11434` (allow the VM subnet in the host firewall). Open WebUI and everything in section 10 stay the same. You lose the "GPU scheduled by Kubernetes" part, so say so in the README.

## 13. Production gaps (for the README and interviews)

- One GPU, one node: no GPU sharing or time slicing, no HA, a single model server.
- The consumer card has only 6 GB VRAM and no data-centre features (no MIG, limited monitoring); real clusters use the NVIDIA GPU Operator with DCGM metrics.
- Passthrough ties the GPU to one VM; real clusters schedule GPUs across many nodes.
- Models are pulled by hand into a PVC; production would pre-load and version them, with image scanning and an access-controlled model registry.
- No authentication in front of Ollama beyond cluster networking (WebUI has accounts); production adds an authenticating gateway and rate limits.
- Inference metrics (tokens/s, queue depth) aren't collected; Linkerd only shows request-level numbers.

## 14. Open items

- [ ] Do sections 3 to 9 in order (reboot 1 is section 3)
- [ ] Pin the chart and image versions after the first working run
- [ ] Vault/ESO and Linkerd integration (section 10)
- [ ] README screenshots and a short demo of chat plus `nvidia-smi` under load
- [ ] Update `tier0-build-log.md` with the new VM (`vm-gpu`, `.104`) and the RAM split
