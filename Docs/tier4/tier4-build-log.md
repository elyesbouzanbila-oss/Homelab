# Tier 4 Build Log: local AI on a GPU node

What I actually built for the AI tier, in the order it happened, with the
mistakes left in. Same shape as the Tier 1, 2 and 3 logs: environment, status,
the work in order, then problems, operating notes, production gaps and open
items. Screenshots are in `Docs/pictures/tier4/`.

Companion to `Setup/tier4-local-ai-gpu.md`, which is the spec.

Last updated: 2026-12-10

---

## 1. Environment

| Item | Value |
|---|---|
| Workstation | OMEN 16 laptop, Windows 11 Pro, Ryzen 9 8940HX, 16 GB RAM |
| Working shell | WSL2 Debian 13 (trixie), `fish` 4.0.2 |
| Cluster host | `homelab-host` (Debian 13), VMs on `br0` from Tier 0 |
| GPU worker | `vm-gpu` (192.168.1.104), Ubuntu 24.04 LTS, **3 vCPU / 3072 MiB / 40 GB** |
| Cluster RAM | `vm-control` 4 GB + `vm-worker-1` 2.5 GB + `vm-worker-2` 2.5 GB + `vm-gpu` 3 GB = 12 GB of 16 GB |
| VM hardware | `q35`, UEFI (OVMF), `host-passthrough` CPU |
| GPU | NVIDIA GTX 1660, 6144 MiB, passed through to the VM (four PCI functions) |
| Driver in the VM | `620.73.04`, CUDA UMD `13.5` |
| k3s | `v1.37.3+k3s1` agent, node label `gpu=nvidia` |
| Device plugin | chart `nvidia-device-plugin` `0.20.2` in `nvidia-device-plugin` |
| RuntimeClass | `nvidia`, applied by ArgoCD from `stacks/gpu/` |
| Ollama | `ollama/ollama:0.40.21` in `ai`, 20 GiB PVC |
| Front end | `ghcr.io/open-webui/open-webui:v0.14.0-slim` in `ai`, 2 GiB PVC |
| Ingress | Traefik v3.7.19, host `ai.local` → `192.168.1.101` |

Node capacity as the scheduler sees it:

```
$ kubectl get node vm-gpu -o jsonpath='{.status.allocatable}'
{"cpu":"3","ephemeral-storage":"38459745250","hugepages-1Gi":"0","hugepages-2Mi":"0",
 "memory":"2957672Ki","pods":"110","nvidia.com/gpu":"1"}
```

2.9 GiB of memory and exactly one GPU. Both numbers drive every choice below.

---

## 2. Status

- [x] VT-d enabled in the BIOS (it was off) and `intel_iommu=on iommu=pt` on the kernel line (reboot 1)
- [x] `nouveau` blacklisted, the four GPU functions bound to `vfio-pci` (reboot 2)
- [x] `vm-worker-1` and `vm-worker-2` resized from 4 GB to 2.5 GB, so `vm-gpu` can have 3 GB
- [x] `vm-gpu` built with `virt-install` and four PCI host devices passed through
- [x] NVIDIA driver `620.73.04` installed in the VM; `nvidia-smi` shows the GTX 1660
- [x] `nvidia-container-toolkit` installed from NVIDIA's apt repository
- [x] k3s agent joined as `vm-gpu`, labelled `gpu=nvidia`, tainted
- [x] `RuntimeClass nvidia` in Git (`stacks/gpu/runtimeclass.yaml`), Application in wave 0
- [x] Device plugin installed from Git, Application in wave 1, pod `Running` on `vm-gpu`
- [x] Node advertises `nvidia.com/gpu: 1`; a smoke-test pod printed `nvidia-smi`
- [x] Ollama in `ai` runs on the GPU node and answers a prompt
- [x] Open WebUI in `ai`, reachable on `ai.local`, talks to Ollama over the cluster network
- [x] Everything after the node itself is deployed by ArgoCD; `ai` is Synced/Healthy
- [x] Phase 10: WebUI key from Vault via ESO and Linkerd injection on `ai` done (§4.8); the Flagger canary of the front end deliberately not built — one GPU cannot run two Ollama pods and the UI has one PVC
- [x] `ai.local` in the Windows hosts file (added by hand next to the test-app names, so it is not in Git; §5.4)

---

## 3. Pre-setup: BIOS, kernel, drivers and the RAM budget

Four things happened before `vm-gpu` existed. None of them is a Kubernetes
object, two of them need a reboot, and all of them are easy to forget when the
log only talks about YAML.

### 3.1 BIOS: turn VT-d on

The host is Intel, so the firmware option is **VT-d** (Intel Virtualization
Technology for Directed I/O). It was off: `dmesg | grep -i DMAR` printed nothing
and the kernel line had no `intel_iommu` option.

In the BIOS, enable VT-d (some boards call it "IOMMU" or "VT-d for DMA
remapping"), keep VT-x on, and keep Above 4G decoding on if the option exists.
Without VT-d there is no IOMMU group for `0000:01:00.0`, and passthrough cannot
work at all.

### 3.2 GRUB: the kernel IOMMU options (reboot 1)

```bash
sudo nano /etc/default/grub
# GRUB_CMDLINE_LINUX_DEFAULT="quiet intel_iommu=on iommu=pt"
sudo update-grub
sudo reboot
```

`iommu=pt` puts the IOMMU in passthrough mode for devices that do not need a
translation domain. It is not required for VFIO, but it keeps a domain off every
other device on the host.

After the reboot:

```bash
sudo dmesg | grep -i -e DMAR -e IOMMU | head
ls /sys/bus/pci/devices/0000:01:00.0/iommu_group/devices/
```

Expected: `DMAR: IOMMU enabled`, and only the four functions `0000:01:00.0` to
`.3` in the group (the `00:01.0` bridge may also appear). The GPU is `01:00.0`
(GTX 1660, TU116) with audio `.1`, USB `.2` and UCSI `.3`. If the group holds
neighbouring devices, stop: the card cannot be isolated on that board, and the
guide's fallback is the only way forward.

### 3.3 Take the card away from `nouveau` (reboot 2)

```bash
# IDs from: lspci -nn -d 10de:
echo "blacklist nouveau" | sudo tee /etc/modprobe.d/blacklist-nouveau.conf
echo "options nouveau modeset=0" | sudo tee -a /etc/modprobe.d/blacklist-nouveau.conf
echo "options vfio-pci ids=10de:1f08,10de:10fa" | sudo tee /etc/modprobe.d/vfio.conf
sudo update-initramfs -u
sudo reboot
```

`vfio-pci` has to claim every function of the card, not just the display one, or
the VM starts with half a device or refuses to start with "device busy". Replace
the IDs with the ones `lspci` prints for your board.

The pass condition is one line per function:

```bash
lspci -nnk -d 10de: | grep -E 'Kernel driver in use'
# Kernel driver in use: vfio-pci   (x4)
```

### 3.4 The RAM budget: workers from 4 GB to 2.5 GB

The host has 16 GB. Before this tier the three VMs claimed 12 GB of it:
`vm-control` 4 GB, `vm-worker-1` 4 GB, `vm-worker-2` 4 GB. A fourth VM at 6 GB
(the guide's original figure) would have needed 18 GB, and at 5 GB it would have
left about 3 GB for Debian itself, Vault and per-VM overhead.

Two plans were on the table:

| Plan | Result | Verdict |
|---|---|---|
| Delete `vm-worker-2`, give `vm-gpu` 5 GB | 4 + 4 + 5 = 13 GB, cluster drops to three nodes | Rejected: a drain, a delete and a lost node |
| Keep both workers, shrink them to 2.5 GB, give `vm-gpu` 3 GB | 4 + 2.5 + 2.5 + 3 = 12 GB | Chosen: same total, four nodes, nothing to delete |

The shrink is safe because the workers were idle in memory terms. Measured
before the change:

| Node | Memory used | Memory requests |
|---|---|---|
| `vm-control` | 2428Mi | (left alone, it was the tightest node) |
| `vm-worker-1` | 1381Mi | 256Mi (6% of 4 GB) |
| `vm-worker-2` | 476Mi | 276Mi (7% of 4 GB) |

At 2560MiB the allocatable amount is about 2.4 GiB, so requests stay near 11–12%
and no pod can go `Pending` because of the resize. The rest of the use is page
cache and emptyDir, which the drain clears.

Procedure, **one worker at a time** so the cluster keeps running, and snapshots
taken while the domain is shut off:

```bash
# on vm-control
kubectl drain vm-worker-1 --ignore-daemonsets --delete-emptydir-data

# on the host
virsh shutdown vm-worker-1                # wait for domstate = shut off
virsh snapshot-create-as vm-worker-1 pre-shrink \
  --description "before the 2.5GB resize" --atomic
virsh setmaxmem vm-worker-1 2560MiB --config
virsh setmem    vm-worker-1 2560MiB --config
virsh start vm-worker-1

# back on vm-control
kubectl wait --for=condition=Ready node/vm-worker-1 --timeout=180s
kubectl uncordon vm-worker-1
kubectl top nodes
```

Then the same for `vm-worker-2`, only after `vm-worker-1` is `Ready` and its pods
are `Running` again. A running domain cannot have its maximum lowered, which is
why the shutdown comes before `setmaxmem`. Raising the maximum later works on a
live domain.

Confirmed after the change:

```
$ virsh dominfo vm-worker-1 | grep -i memory
Max memory:     2621440 KiB
Used memory:    2621440 KiB
$ virsh dominfo vm-worker-2 | grep -i memory
Max memory:     2621440 KiB
Used memory:    2621440 KiB
```

2621440 KiB is exactly 2.5 GiB. And the result the scheduler sees:

| Node | CPU | Memory |
|---|---|---|
| `vm-control` | 354m (17%) | 2428Mi (62%) |
| `vm-worker-1` | 160m (8%) | 1381Mi (55%) |
| `vm-worker-2` | 78m (3%) | 476Mi (19%) |

The two workers now use 1857Mi of their 5120MiB together — 36% — so there is
more room than the plan needed.

That is also why `vm-gpu` gets **3072 MiB and not the guide's 6144**: the model
lives in the card's 6 GB of VRAM, and the VM only needs working memory for the
OS, the k3s agent, the device plugin and the Ollama process. The corollary is in
the Ollama manifest: a `4Gi` limit could never be scheduled on a 3 GiB node, so
it is `2500Mi`. If a larger model gets OOM-killed later, raise the cap first
(`virsh setmaxmem vm-gpu 4096MiB --config` works on a running domain), and the
manifest limit to match.

## 4. What I did, in order

### 4.1 The GPU VM

The GPU is the one piece of hardware the earlier tiers never touched. The host
gives it to `vm-gpu` through VFIO, so the Debian host itself has no driver and
no `nvidia-smi` — the card belongs to the VM from boot:

```bash
virt-install --name vm-gpu \
  --memory 3072 --vcpus 3 \
  --disk path=/var/lib/libvirt/images/vm-gpu.qcow2,size=40 \
  --machine q35 --boot uefi \
  --cpu host-passthrough \
  --host-device pci_0000_01_00_0 --host-device pci_0000_01_00_1 \
  --host-device pci_0000_01_00_2 --host-device pci_0000_01_00_3 \
  --network bridge=br0 \
  --cloud-init user-data=/home/chief/vm-config/user-data,meta-data=/home/chief/vm-config/meta-data-vm-gpu,network-config=/home/chief/vm-config/network-config-vm-gpu \
  --import --noautoconsole
```

All four functions of the card have to go to the VM, not just the display
function, or the driver loads half a device. Static address `192.168.1.104`,
same cloud-init pattern as the workers (`Configs/vm-config/`).

![create the GPU VM](<../pictures/tier4/VM setup/Create_VM.png>)

![GPU information in the VM](<../pictures/tier4/VM setup/GPU_information.png>)

![a snapshot before the driver work](<../pictures/tier4/VM setup/Create_VM_snapshot.png>)

### 4.2 Driver and container toolkit

Ubuntu's `nouveau` has to be gone before the NVIDIA driver is useful, and the
toolkit is what lets containerd hand a GPU to a container:

```bash
sudo apt-get update && sudo apt-get install -y nvidia-driver-620
curl -fsSL https://nvidia.github.io/libnvidia-container/gpgkey \
  | sudo gpg --dearmor -o /usr/share/keyrings/nvidia-container-toolkit-keyring.gpg
# then the toolkit list from NVIDIA's repo, signed by that keyring
sudo apt-get install -y nvidia-container-toolkit
nvidia-smi
```

`nvidia-container-toolkit` is not in the Ubuntu archive, so the NVIDIA apt
repository comes first. k3s detects the toolkit when the agent starts — there is
no `nvidia-ctk runtime configure` step, and the containerd `nvidia` handler
appears on its own.

![update the drivers](<../pictures/tier4/VM setup/updating_drivers.png>)

![check the drivers](<../pictures/tier4/VM setup/checking_drivers.png>)

![install the container toolkit](<../pictures/tier4/VM setup/installing_nvidia_container_toolkit.png>)

![toolkit verification](<../pictures/tier4/VM setup/nvidia_container_verification.png>)

![firewall, same as Tier 0](<../pictures/tier4/VM setup/ufw_setup_(same_as_tier0).png>)

### 4.3 Join k3s and light up the GPU

```bash
# on vm-gpu
curl -sfL https://get.k3s.io | K3S_URL=https://192.168.1.101:6443 K3S_TOKEN=... sh -
# on vm-control
kubectl label node vm-gpu gpu=nvidia
kubectl taint node vm-gpu nvidia.com/gpu=present:NoSchedule
```

The label is the selector every GPU pod uses. The taint keeps ordinary workloads
off the node — the GPU node has 3 GiB of memory, and it is there for the model.

![install k3s and join the cluster](<../pictures/tier4/VM setup/installing_k3s_and_joining_the_cluster.png>)

![verify the node](<../pictures/tier4/VM setup/verify.png>)

### 4.4 RuntimeClass before the device plugin

The device plugin runs with `runtimeClassName: nvidia`, so that class has to
exist first. It started life in `stacks/ai/` next to Ollama, which is wrong:
Ollama is wave 1, the plugin is wave 1, the RuntimeClass is wave 0. A class that
lives inside a wave-1 Application cannot be there when wave 1 starts.

So it moved to its own folder with its own Application:

```
stacks/gpu/runtimeclass.yaml          RuntimeClass nvidia
argocd/gpu-runtimeclass.yaml          wave 0
argocd/nvidia-device-plugin.yaml      wave 1
stacks/ai/ollama.yaml
stacks/ai/open-webui.yaml
argocd/ai.yaml                        wave 1
```

The plugin Application is a Helm Application with two non-default values:

```yaml
runtimeClassName: nvidia
affinity: null            # the chart's default waits for NFD labels this cluster does not run
nodeSelector: {gpu: nvidia}
tolerations:
  - {key: nvidia.com/gpu, operator: Exists, effect: NoSchedule}
```

The chart's default affinity expects `feature.node.kubernetes.io/pci-10de.present`,
a label the Node Feature Discovery daemonset writes. There is no NFD here, so
with the default the plugin pod would sit `Pending` forever. Dropping the
affinity and selecting the node by its own label is the fix.

The chart is pinned to `0.20.2` (the current chart) instead of the guide's `*`.

![the nvidia namespace](<../pictures/tier4/ai setup/verify_the_nvidia_namespace.png>)

### 4.5 GPU smoke test, then Ollama

A throwaway pod proves the whole chain — runtime class, plugin, driver — before
a model is involved:

```bash
kubectl run gpu-test --rm -it --restart=Never \
  --image=nvidia/cuda:12.6.0-base-ubuntu24.04 \
  --overrides='{"spec":{"runtimeClassName":"nvidia","nodeSelector":{"gpu":"nvidia"},
  "tolerations":[{"key":"nvidia.com/gpu","operator":"Exists","effect":"NoSchedule"}]}}' \
  -- nvidia-smi
```

Output: GTX 1660, 6144 MiB, driver `620.73.04`, CUDA UMD `13.5`, bus
`00000000:03:00.0`, 0 MiB used. The `Unable to use a TTY` warning is harmless —
`-it` with no terminal attached.

![the GPU smoke test](<../pictures/tier4/ai setup/GPU_smoke_test.png>)

Ollama is one Deployment, one PVC, one Service. Two values matter on a 3 GiB
node: `strategy: Recreate` (one GPU, so two pods must never overlap) and a
memory limit **under** the node size:

```yaml
image: ollama/ollama:0.40.21        # pinned; :latest re-pulls on every start
limits: {nvidia.com/gpu: 1, memory: 2500Mi}
requests: {cpu: 500m, memory: 2Gi}
```

`4Gi` from the first draft could never be scheduled, and a limit above 2.9 GiB
would have been an OOM kill waiting for a model load.

### 4.6 Open WebUI

`stacks/ai/open-webui.yaml`: a 2 GiB PVC, one Deployment on port 8080, a Service
on port 80, and an Ingress for `ai.local` through Traefik.

Two decisions worth stating:

- **`v0.14.0-slim`**, pinned. The full image is about 1.6 GB; the slim build is
  about 197 MB. On this link (see 5.1) that difference is twenty minutes.
- **Kept off the GPU node** with a `nodeAffinity` on `gpu DoesNotExist`. Ollama
  already asks for 2 GiB of 2.9 GiB, so the UI belongs on a worker.

The first version of this file did not parse at all: the Service had `ports` and
`selector` indented under a one-line `metadata:` map, `ports` appeared twice, and
the Ingress had `paths:` directly under `host:` with no `http:` key. See 5.2.

![the Open WebUI pod](<../pictures/tier4/ai setup/pen-webui_pod_built.png>)

![the ai namespace, with Ollama on vm-gpu](<../pictures/tier4/ai setup/ai_namespace_and_pods_landed_on_vm-gpu.png>)

### 4.7 Pull a model and use it

```bash
kubectl -n ai exec deploy/ollama -- ollama pull llama3.2:1b
kubectl -n ai exec deploy/ollama -- ollama run llama3.2:1b "Say hello in one sentence."
```

Then `http://ai.local`, first account becomes admin, chat. The model lives on the
20 GiB PVC, so it survives pod restarts and is pulled again only after a
`kubectl delete pvc`.

![pulling the model](<../pictures/tier4/ai setup/pulling_ollama_model.png>)

![the model answers](<../pictures/tier4/ai setup/verify_the_model_works.png>)

![Open WebUI in the browser](<../pictures/tier4/ai setup/test_open-webui.png>)

### 4.8 Phase 10: Vault secret for the UI, Linkerd on `ai` (2026-12-10)

The last piece reuses Tiers 2 and 3 for the AI stack. Two parts shipped, one was
skipped on purpose.

**Vault/ESO for `WEBUI_SECRET_KEY`.** The key now lives at `secret/ai/webui` on the
host Vault (key `secret_key`, set by hand with `openssl rand -hex 32 | vault kv put
secret/ai/webui secret_key=-` — never printed, never in Git). `Scripts/vault-ai-setup.sh`
wrote the policy and the Kubernetes-auth role `ai-webui`, bound to service account
`eso-vault` in namespace `ai` and allowed to read exactly `secret/data/ai/webui`.

In Git, `stacks/ai/` gained the same triple the test app uses: `eso-serviceaccount.yaml`,
`secretstore.yaml` (server `https://192.168.1.124:8200`, CA from the `vault-ca` ConfigMap),
`externalsecret.yaml` (`open-webui-secret`, remote key `ai/webui`, refresh 1m) and
`vault-ca.yaml`. `open-webui.yaml` sets `WEBUI_SECRET_KEY` from that Secret, so the app no
longer writes a key into its PVC. ESO reported `SecretStore Valid` and `ExternalSecret
SecretSynced` (the first two `UpdateFailed` events were from before the secret existed).

Getting there took three tries, all TLS or file-permission problems on the client side:
`VAULT_ADDR` unset made the CLI default to `127.0.0.1:8200`, which the certificate does not
cover (it is valid for `192.168.1.124`); `sudo` stripped both the environment and the login;
and `/opt/vault/tls/tls.crt` is root-only, so the usable copy is `~/vault-ca.crt` — the public
certificate extracted from `stacks/ai/vault-ca.yaml`. `vault status`, `vault login` and the
`kv put` all ran without `sudo` after that.

**Linkerd on `ai`.** `stacks/ai/namespace.yaml` now owns the Namespace with the annotation
`linkerd.io/inject: enabled`, replacing the `CreateNamespace=true` side effect (which stays
in `argocd/ai.yaml`, harmless). Injection happens at pod creation, so the rollout the secret
change caused produced a new Open WebUI pod at **2/2** — UI plus proxy. The Ollama pod,
created before the annotation, still runs 1/1 until its next rollout.

**Flagger: not built.** A canary of the front end was the only idea, and it is not worth the
second PVC and the Service juggling for a one-user UI. Revisit only if the front end grows.

---

## 5. Problems hit and what fixed them

### 5.1 The Ollama pod sat in `ContainerCreating` for 22 minutes

Every event looked healthy except the last one: `Pulling image`, then nothing.

```
Normal  Scheduled  26m     Successfully assigned ai/ollama-869d96899f-fx9sx to vm-gpu
Normal  Pulling    26m     Pulling image "ollama/ollama:0.40.21"
Normal  Pulled     3m29s   Successfully pulled image in 22m31.364s. Image size: 3473186827 bytes.
```

The image is 3.47 GB, not the 1.8 GB the guide implies, and this link does about
2.5 MB/s — so 22 minutes is arithmetic, not a fault. Two things made it look like
a failure: ArgoCD showed the `ai` Application **Degraded** the whole time (a pod
that is not Ready yet is not Healthy), and `kubectl logs --previous` said the
container did not exist, which is true while it is still being downloaded.

The checks that separated "slow" from "broken":

```bash
kubectl -n ai describe pod -l app=ollama | sed -n '/Events:/,$p'   # Pulling, no error
curl -s -o /dev/null -w '%{http_code}\n' https://registry-1.docker.io/v2/   # 401 = reachable
```

`401` from the registry root is the healthy answer: it means DNS and TLS work and
the registry wants a token. `000` would have meant a network problem in the VM.

`crictl` is not installed on `vm-gpu` by default, so `sudo crictl images` fails
with `command not found` — kubelet's own events are enough.

### 5.2 The Open WebUI manifest did not parse

The guide's version is close but not valid YAML. Three separate faults:

```yaml
metadata: {name: open-webui, namespace: ai}
  ports: [{name: http, port: 80, targetPort: 8080}]   # nothing can be indented here
  selector: {app: open-webui}
  ports: [...]                                        # duplicate key
...
    - host: ai.local
        paths:                                          # no http: key above this
```

`yaml.safe_load_all` stopped at the Service with
`expected <block end>, but found '<block mapping start>'`. Fixed by adding
`spec:`, keeping one `ports` entry, and writing the Ingress as
`host → http → paths`. The tag also moved from `v0.2.7` (2024) to `v0.14.0-slim`,
and the file was converted from CRLF to LF like the other manifests.

### 5.3 `stacks/ai: app path does not exist`

ArgoCD refused to generate the `ai` Application while the folder was in the
working tree only. After the push it still refused, with the same message and a
`(cached)` note — the repo server was serving a manifest-generation result from
before the commit:

```bash
kubectl -n argocd annotate application ai argocd.argoproj.io/refresh=hard --overwrite
```

Worth knowing: this error has two causes, an uncommitted path and a stale cache,
and only the second one survives a push. The quick test is to compare the
Application's sync revision with `git rev-parse origin/master`.

A related case-sensitivity trap: `Stacks/ai` and `stacks/ai` are the same folder
on Windows, but ArgoCD reads the Git tree, where only the exact case exists. The
Application path has to match what `git ls-tree` prints, not what Explorer shows.

### 5.4 `Server Not Found` on `ai.local`

The name did not resolve on the laptop. The Windows hosts file had
`dev.test-app.local prod.test-app.local` on the `192.168.1.101` line but no
`ai.local`, and `getaddrinfo` failed. This is a client-side name, so the cluster
can be perfectly healthy and the browser still cannot reach it:

```
192.168.1.101 dev.test-app.local prod.test-app.local ai.local
```

Then `ipconfig /flushdns`. The `ai` Ingress is the only place the name appears —
nothing in Kubernetes knows about the hosts file.

### 5.5 Problems table

| Problem | Cause | Fix |
|---|---|---|
| `dmesg` shows no `DMAR` lines | VT-d off in the BIOS, and no `intel_iommu` on the kernel line | Enable VT-d, add `intel_iommu=on iommu=pt`, `update-grub`, reboot |
| Workers at 4 GB left no room for a fourth VM | 16 GB host, 12 GB already assigned | Shrink both workers to 2.5 GB: drain, shut down, `setmaxmem`/`setmem`, start |
| `setmaxmem` will not lower the maximum | The domain is running | Shut it down, `setmaxmem --config`, then start |
| VM would not start, device busy | `nouveau` held the card | blacklist `nouveau`, `update-initramfs -u`, reboot |
| `nvidia-smi` in the VM: no devices | only one PCI function passed through | pass all four `01:00.*` functions |
| `nvidia-container-toolkit` not found in apt | not in the Ubuntu archive | add NVIDIA's apt repo and keyring first |
| Device plugin `Pending` forever | chart default affinity waits for NFD labels | `affinity: null` + `nodeSelector: {gpu: nvidia}` |
| RuntimeClass missing when wave 1 ran | it lived in `stacks/ai/`, a wave-1 Application | move it to `stacks/gpu/` with a wave-0 Application |
| Ollama pod `Pending`, "insufficient nvidia.com/gpu" | plugin not running yet | sync wave 0 (RuntimeClass) before wave 1 |
| `ai` Application: `app path does not exist` | path uncommitted, then a stale repo cache | commit, push, `refresh=hard` |
| `ai` Application `Degraded` with a `ContainerCreating` pod | 3.47 GB image at ~2.5 MB/s | wait; confirm with `describe pod` events and a registry `curl` |
| Open WebUI manifest rejected | invalid YAML: misindented Service, duplicate keys, Ingress without `http:` | fix the structure, verify with a strict YAML load |
| `ai.local`: `Server Not Found` | name absent from the Windows hosts file | add it next to the test-app names, `ipconfig /flushdns` |
| `sudo crictl: command not found` on `vm-gpu` | crictl is not part of the k3s install path used here | use `kubectl describe pod` events instead |

---

## 6. Operating notes

- **One GPU, one Ollama replica.** `strategy: Recreate` is what keeps a rollout
  from asking for a second `nvidia.com/gpu` that does not exist.
- **Memory is the tight resource**, not VRAM. The node has 2.9 GiB; Ollama
  requests 2 GiB and is limited to 2500Mi. Anything else that lands on `vm-gpu`
  competes with the model. The WebUI is pinned to the workers for this reason.
- `kubectl -n ai get pods -o wide` should show Ollama on `vm-gpu` and Open WebUI
  on a worker. If Ollama is on a worker, the node selector or the taint toleration
  is wrong, and it will run on CPU without saying so.
- Models are files on the PVC, not Git objects. `ollama list` inside the pod is
  the inventory.
- `kubectl -n ai logs deploy/ollama` prints the GPU detection at start. If it
  says CPU only, check `runtimeClassName` and the GPU limit before anything else.
- The `ai` namespace has a manifest since Phase 10: `stacks/ai/namespace.yaml` owns it and
  carries `linkerd.io/inject: enabled`. `CreateNamespace=true` in `argocd/ai.yaml` is still
  there and now redundant. Pods created before the annotation (Ollama) run unmeshed until
  their next rollout; new pods come up with the proxy.
- Pulling a new model is the slow part of every experiment on this link. Budget
  minutes per gigabyte, and pull while doing something else.

---

## 7. Production gaps (what to say in an interview)

- **One GPU, no sharing.** No time-slicing, no MIG, no queue. A second GPU
  workload waits, and a failed pod blocks the card until it restarts.
- **No inference metrics.** `ai` is meshed since Phase 10, but only for pods created after
  the annotation — the Ollama pod still runs without a proxy. Tokens per second and queue
  depth are not measured at all.
- **Models are pulled by hand** into a PVC. No registry, no digest pinning, no
  signed artifacts — "the model is the deployment" is not true here yet.
- **The GPU node is 3 GiB of RAM.** That caps the model size twice over (VRAM at
  6 GB, RAM at 3 GB) and is why the memory limit had to be lowered by hand.
- **Passthrough means no host fallback.** The card is bound to `vfio-pci`, so the
  host cannot use it, and `vm-gpu` is a single point of failure for the tier.
- **The WebUI key is in Vault, rotation needs a restart.** `WEBUI_SECRET_KEY` comes from
  `secret/ai/webui` through ESO (Phase 10), so it is no longer generated into the PVC. A
  rotated value still reaches only new pods — the running UI keeps its startup key.
- **Ingress is plain HTTP** with a hosts-file name, same shortcut as Tier 1.

---

## 8. Open items

- [x] Phase 10 done (§4.8): `WEBUI_SECRET_KEY` from Vault/ESO, Linkerd injection for `ai`
- [ ] A Flagger canary for the front end only — deliberately not built: the GPU cannot run
  two Ollama pods and the UI has one PVC
- [ ] Reboot test: host reboot, unseal Vault, check `virsh list --all`, the four
  nodes, the device plugin and a chat reply — the model should come back from the PVC
- [ ] Screenshots for `tier4-node-gpu-capacity.png`, `tier4-argocd-ai.png` and
  `tier4-gpu-under-load.png` (`nvidia-smi` during generation) are still missing
- [x] `stacks/ai/` has a `Namespace` manifest since Phase 10 (`namespace.yaml`, with the
  Linkerd injection annotation); the `CreateNamespace=true` side effect is now redundant
- [x] README: this log is linked and Tier 4 is marked done (the reboot test above
  stays open as a verification, not as a blocker for the build being complete)
