# Debian host, KVM/libvirt, cloud-init

| | |
|---|---|
| **Tier** | 0 (and again in 4, for the GPU VM) |
| **Version here** | Debian 13 headless on the host, Ubuntu 24.04 cloud images in the VMs |
| **Managed by** | hand, on the host (`Scripts/create-vms.sh`, `Scripts/create-vm-gpu.sh`). Nothing under `argocd/` or `stacks/` |

## What it does

Three jobs, in one layer:

1. **KVM/libvirt** turns one physical machine into four virtual machines that act like
   four servers: separate memory, separate disks, one bridge network (`br0`).
2. **cloud-init** builds a VM from a shared image and a small text description per VM —
   user, SSH key, hostname and network — so a new node is a file edit, not a manual install.
3. The bridge gives every VM a real LAN address (`.101`–`.104`), so the laptop, the host
   and the VMs all talk to each other like physical machines.

## Why I used it

I needed a real multi-node cluster — a control plane, two workers, and later a GPU node —
on one machine I already owned, with 16 GB of RAM and a spare GPU. libvirt is the standard
tool for that on Linux, and it has one property that matters at small scale: a VM is a
file-backed disk plus a small XML domain definition. I can snapshot it, clone it, shrink
its RAM and start it again, without reinstalling anything.

cloud-init is what makes those VMs reproducible. Four nodes with four different users,
keys and IPs, all from the same base image and the same `user-data`, written down in
`Configs/vm-config/`. I do not have to remember how a node was built; I can read it.

## How it is set up here

| Item | Value |
|---|---|
| Host | `homelab-host`, Debian 13, Cockpit on `:9090`, Vault on `:8200` |
| VMs | `vm-control` 4 GB, `vm-worker-1`/`vm-worker-2` 2.5 GB, `vm-gpu` 3 GB, IPs `.101`–`.104` |
| Images | overlay disks over one downloaded Ubuntu noble cloud image (`qcow2`) |
| Network | static addresses on `br0`, netplan through cloud-init |
| GPU | passed through with `--host-device` (Tier 4) |

The memory is the real constraint, and it drove a Tier 4 decision: the workers were
shrunk from 4 GB to 2.5 GB (measured at 256 MiB of requests) so `vm-gpu` could have 3 GB,
keeping the four VMs at 12 GB of the host's 16 GB.

## What it does not do

- **No VM is highly available.** One host, one power supply, one point of failure. A reboot
  takes the whole lab down and Vault comes back sealed.
- **No overcommit margin to speak of.** All four VMs together claim 12 of 16 GB, so the host
  has no room for a mistake.
- **The host is not hardened.** Cockpit and Vault listen on the LAN; there is no firewall
  policy beyond `ufw` inside the VMs.
- **Snapshots are hand-made.** Nothing verifies that a snapshot actually boots.

## Where to see it

- Guide: [Tier 0](../Setup/tier0-host-setup.md), [Tier 4 pre-setup](../Docs/tier4/tier4-build-log.md#3-pre-setup-bios-kernel-drivers-and-the-ram-budget)
- Configs: `Configs/vm-config/`
- Scripts: `Scripts/create-vms.sh`, `Scripts/create-vm-gpu.sh`
- Log: [Tier 0](../Docs/tier0/tier0-build-log.md)
