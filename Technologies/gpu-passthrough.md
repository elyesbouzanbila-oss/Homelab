# GPU passthrough: VFIO, the NVIDIA driver, the container toolkit

| | |
|---|---|
| **Tier** | 4 (pre-setup §3.1–3.3 of the build log) |
| **Version here** | GTX 1660 (TU116, 6144 MiB) at `01:00.0`–`.3`; driver `620.73.04`, CUDA UMD `13.5` |
| **Managed by** | hand on the host and in the VM. Nothing here is a Kubernetes object; `Scripts/create-vm-gpu.sh` and `Scripts/gpu-node-setup.sh` script the parts that repeat |

## What it does

Three layers, each of which hands the card to the next:

1. **VFIO passthrough** gives the physical PCI functions to the VM instead of the host.
   VT-d (Intel's IOMMU) is what makes that safe: it puts the device in its own DMA domain
   so the VM cannot write arbitrary host memory. The four functions of one card — display
   `.0`, audio `.1`, USB `.2`, UCSI `.3` — must all go, or the driver loads half a device.
2. **The NVIDIA driver inside the VM** is what makes the card usable there: `nvidia-smi`,
   CUDA, and the userspace libraries a container needs.
3. **The container toolkit** is the bridge between the driver and containerd. It installs
   a `nvidia` runtime handler and injects the driver libraries into GPU containers, so a
   pod can request the device and the runtime can open it.

## Why I used it

**The point of the tier is that Kubernetes schedules the GPU.** That sentence only holds
if the GPU is a schedulable resource *inside* the cluster, which means it has to be
visible to one node's kubelet. Passthrough is how a VM node gets a real device, and the
toolkit is how that device reaches a container. The fallback (driver on the host, Ollama
as a systemd service reached over the network, Tier 4 guide §12) loses exactly the part
worth keeping, which is why it stays a fallback and not the plan.

**VFIO over anything cleverer.** There is no vGPU licence, no MIG (a 1660 cannot do it),
no sharing. One card, one VM, four functions. The simplicity is the feature: when
`nvidia-smi` prints nothing, there is a short list of things that can be wrong.

## How it is set up here

| Item | Value |
|---|---|
| BIOS | VT-d on (it was off: no `DMAR` lines, no IOMMU group) |
| Kernel | `intel_iommu=on iommu=pt` on the GRUB line, `update-grub`, reboot 1 |
| Host driver | `nouveau` blacklisted; `vfio-pci ids=10de:1f08,10de:10fa` claims all four functions |
| VM | `q35`, UEFI/OVMF, `host-passthrough` CPU, four `--host-device` entries |
| In the VM | `nvidia-driver-620`, then the toolkit from NVIDIA's apt repo (not in Ubuntu's archive) |
| Runtime | k3s detects the toolkit at agent start and registers the `nvidia` handler — no `nvidia-ctk runtime configure` |

Two consequences of that shape are worth knowing. The host has no driver at all, so there
is no `nvidia-smi` on `homelab-host` and no way to fall back to the card on the host; and
the toolkit arriving *after* k3s starts means an agent restart before the `nvidia` handler
appears in the containerd config.

## What it does not do

- **No sharing, no queue.** One GPU, one pod. A second workload waits, and a stuck pod
  holds the card until it restarts.
- **No live migration.** A VM with a passed-through device cannot migrate between hosts.
  (There is one host, so this costs nothing here — and is exactly why it would matter
  anywhere else.)
- **The IOMMU group is a hard stop, not a warning.** If the board groups the card with
  neighbouring devices, isolation is impossible and the answer is the guide's fallback,
  not a workaround.
- **The VM is a single point of failure for the whole AI tier.** Total, as above.

## Where to see it

- Log: [Tier 4 §3.1–3.4 pre-setup, §4.1–4.2](../Docs/tier4/tier4-build-log.md)
- Scripts: `Scripts/create-vm-gpu.sh`, `Scripts/gpu-node-setup.sh`
- Screenshots: `Docs/pictures/tier4/VM setup/` (`updating_drivers.png`, `nvidia_container_verification.png`)
