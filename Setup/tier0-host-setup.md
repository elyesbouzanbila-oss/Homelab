# Tier 0 Project: The Homelab Host (Debian + KVM/libvirt + Cockpit)

> **Goal:** Turn your desktop into a headless virtualization server that hosts the VMs for Tiers 1–3, managed from your laptop.
> **What it proves:** Linux server administration, virtualization (KVM/libvirt), Linux bridge networking, cloud-init automation, snapshot/rollback discipline.
> **Time estimate:** 1 weekend.
> **Prerequisite:** Nothing. This comes first.

> **Version note:** Debian, libvirt and cloud-init move on. Commands here follow the official docs and community guides as of December 2026, but I could not test them on your machine. If one fails, read the error, check the matching official page (section 9), and adjust. Take snapshots as you go (Phase 5) so mistakes are cheap.

---

## 1. Overview

### What you're building

```
 Laptop (Windows 11 + WSL2)            Desktop (Debian 13, headless, wired Ethernet)
 ┌───────────────────────┐             ┌───────────────────────────────────────────┐
 │ WSL2 Ubuntu           │   SSH /     │ Host: Debian + KVM/libvirt + Cockpit      │
 │  kubectl helm argocd  │◄── HTTPS ──►│   Vault (native service, Tier 2)          │
 │  linkerd vault git    │   LAN       │   br0 (bridge on the Ethernet NIC)        │
 │ Browser → Cockpit :9090│            │ ┌────────────┬────────────┬────────────┐  │
 └───────────────────────┘             │ │ vm-control │vm-worker-1 │vm-worker-2 │  │
                                       │ │ k3s server │ k3s agent  │ k3s agent  │  │
                                       │ └────────────┴────────────┴────────────┘  │
                                       │   all VMs get real LAN IPs through br0    │
                                       └───────────────────────────────────────────┘
```

### Why this layout

- The desktop stays on 24/7, so the cluster is always reachable. The laptop sleeps and roams, so it's your workstation, not a server.
- A headless host spends almost no RAM on itself, which matters with 16 GB.
- Bridged networking gives each VM a real LAN IP, so the rest of the guides (kubeconfig, ingress, ArgoCD, Vault) work without port forwarding.
- Vault runs **on the host, outside the cluster**, as a normal service. That keeps Tier 2's "secrets store lives outside the cluster" design without a VM.
- GitHub replaces a self-hosted Gitea: it saves a VM, and recruiters can see the repo.

### Hardware

| Machine | Spec | Role |
|---|---|---|
| Desktop | Intel 8th gen, 16 GB RAM, 256 GB SSD | Debian host: libvirt, Cockpit, Vault |
| Laptop | Ryzen 9 HX, 16 GB RAM, Windows 11 + WSL2 | Admin workstation |

### Resource budget (desktop, 16 GB)

| Item | RAM | Disk (thin) |
|---|---|---|
| Host (Debian headless + Vault + Cockpit) | ~1.5 GB | ~15 GB |
| `vm-control` (2 vCPU) | 4 GB | up to 30 GB |
| `vm-worker-1` (2 vCPU) | 4 GB | up to 30 GB |
| `vm-worker-2` (2 vCPU) | 4 GB | up to 30 GB |
| **Total** | **~13.5 GB** | **~105 GB used at most** |

That leaves headroom for Tiers 1 and 2. Tier 3 (Linkerd + Prometheus + Flagger) is tight; watch `kubectl top nodes`. If a node runs out of memory, shrink one worker to 3 GB rather than starving the host.

With 3 VMs × 2 vCPU on a 4–6 core CPU, you are overcommitting CPU slightly. That's fine for a lab.

### IP plan (example; use your own subnet)

| Name | IP | Notes |
|---|---|---|
| Router | 192.168.1.1 | |
| Debian host (`br0`) | 192.168.1.100 | Cockpit :9090, Vault :8200. Reserve this in your router's DHCP settings |
| `vm-control` | 192.168.1.101 | k3s server |
| `vm-worker-1` | 192.168.1.102 | k3s agent |
| `vm-worker-2` | 192.168.1.103 | k3s agent |

Keep these outside your router's DHCP pool, or use reservations, so nothing else claims them.

---

## 2. Prerequisites

- [ ] Desktop connected to the router with an **Ethernet cable** (Wi-Fi interfaces cannot be bridged for VMs)
- [ ] A USB stick (≥ 2 GB) for the Debian installer
- [ ] **Backup of anything you want to keep on the desktop.** Installing Debian wipes the disk
- [ ] A keyboard and monitor for the desktop during setup (you'll need them again if the bridge config goes wrong)
- [ ] Your laptop on the same LAN

---

## 3. Step-by-Step Build

### Phase 1: Install Debian (headless)

**1.1 Check virtualization is on**

Reboot the desktop into BIOS/UEFI and make sure Intel Virtualization Technology (VT-x) is enabled. You can confirm after installing Debian:

```bash
egrep -c '(vmx|svm)' /proc/cpuinfo      # should print a number greater than 0
sudo apt install -y cpu-checker && sudo kvm-ok
```

**1.2 Create the installer USB**

Download the Debian 13 "netinst" ISO from debian.org and write it to the USB stick (Rufus or balenaEtcher on Windows; in Rufus choose DD mode if asked).

**1.3 Install**

Boot the desktop from the USB (text installer is fine). Choices that matter:

- **Root password:** leave it **empty**. Debian then installs `sudo` and gives your normal user admin rights.
- **Partitioning:** guided, use the whole disk, "all files in one partition" is fine for a lab.
- **Software selection:** untick any desktop environment. Select **SSH server** and **standard system utilities** only.

**1.4 First login and updates**

```bash
# On the desktop console (or over SSH once you know its IP)
sudo apt update && sudo apt upgrade -y
sudo apt install -y curl wget git vim htop
sudo hostnamectl set-hostname homelab-host
```

**1.5 SSH from the laptop**

In WSL2 on the laptop:

```bash
ssh-keygen -t ed25519 -C "homelab"       # skip if you already have a key
ssh-copy-id <your-user>@<desktop-ip-from-DHCP>
ssh <your-user>@<desktop-ip-from-DHCP>
```

From here on you can work over SSH. Keep the monitor and keyboard connected for the next phase.

---

### Phase 2: Create the bridge (`br0`)

The bridge makes the host's Ethernet port act like a switch that your VMs plug into.

> **Do this at the physical console.** A typo in network config can cut off SSH, and you'll need the keyboard to fix it.

**2.1 Find your NIC name**

```bash
ip -br link
# e.g. enp3s0 (ignore lo and any Wi-Fi interface)
```

**2.2 Install bridge tools and back up the config**

```bash
sudo apt install -y bridge-utils
sudo cp /etc/network/interfaces /etc/network/interfaces.bak
```

**2.3 Edit `/etc/network/interfaces`**

Replace the lines that configure your NIC (installer DHCP lines like `allow-hotplug enp3s0` / `iface enp3s0 inet dhcp`) so the file looks like this, with your NIC name:

```
auto lo
iface lo inet loopback

# Physical NIC: no IP of its own, it is a port on the bridge
auto enp3s0
iface enp3s0 inet manual

# The bridge carries the host's IP
auto br0
iface br0 inet dhcp
    bridge_ports enp3s0
    bridge_stp off
    bridge_fd 0
    bridge_maxwait 0
```

This uses DHCP on the bridge. In your router, **reserve 192.168.1.100 for the host's MAC address** so the host always gets the same IP. (If your router can't do reservations, switch to `iface br0 inet static` with `address`, `netmask`, `gateway`, and set DNS in `/etc/resolv.conf`.)

**2.4 Apply**

The safest way is to reboot and let it come up cleanly:

```bash
sudo reboot
```

**2.5 Verify**

```bash
ip -br addr show br0        # br0 has the host IP; the NIC has none
brctl show                  # br0 lists your NIC as a port
ping -c 3 1.1.1.1
```

If networking is broken, restore the backup at the console:

```bash
sudo cp /etc/network/interfaces.bak /etc/network/interfaces && sudo reboot
```

---

### Phase 3: Install libvirt and Cockpit

**3.1 Install KVM, libvirt and tools**

```bash
sudo apt install -y qemu-system-x86 qemu-utils libvirt-daemon-system libvirt-clients virtinst
sudo adduser $USER libvirt
sudo adduser $USER kvm
# log out and back in so the groups apply
```

**3.2 Verify**

```bash
virsh list --all                  # empty list, no errors
sudo systemctl status libvirtd --no-pager | head -5
```

**3.3 Install Cockpit (web UI)**

```bash
sudo apt install -y cockpit cockpit-machines
```

Open `https://192.168.1.100:9090` from your laptop (accept the self-signed certificate warning) and log in with your Debian user. You'll see CPU/RAM/disk graphs, a terminal, and a **Virtual machines** page. Cockpit may warn that networking isn't managed by NetworkManager. That's expected because you used `/etc/network/interfaces`.

> Cockpit is for convenience. Everything it does is also available with `virsh`, and the guide uses `virsh` for repeatability.

---

### Phase 4: Create the VMs with cloud-init

Instead of clicking through an installer three times, you'll boot each VM from the official Ubuntu cloud image and let cloud-init set the hostname, user, SSH key and IP. This is repeatable and is a real DevOps skill.

**4.1 Download the base image (once)**

```bash
cd /var/lib/libvirt/images
sudo wget https://cloud-images.ubuntu.com/noble/current/noble-server-cloudimg-amd64.img -O noble-base.img
```

Each VM gets its own thin disk layered on this base. Don't delete or move `noble-base.img` while VMs use it.

**4.2 Create a working folder for cloud-init files**

```bash
mkdir -p ~/vm-config && cd ~/vm-config
```

Copy the **laptop's** public key (`cat ~/.ssh/id_ed25519.pub` in WSL2) for the next step.

**4.3 `user-data` (shared by all VMs)**

```yaml
#cloud-config
users:
  - name: <your-user>
    sudo: ALL=(ALL) NOPASSWD:ALL
    shell: /bin/bash
    lock_passwd: true
    ssh_authorized_keys:
      - ssh-ed25519 AAAA...your-laptop-public-key... homelab
ssh_pwauth: false
package_update: true
packages:
  - qemu-guest-agent
  - curl
  - git
  - vim
  - htop
runcmd:
  - systemctl enable --now qemu-guest-agent
```

**4.4 Per-VM `meta-data` and `network-config`**

For `vm-control` (repeat for the others, changing the names and IPs):

```yaml
# meta-data-vm-control
instance-id: vm-control
local-hostname: vm-control
```

```yaml
# network-config-vm-control
version: 2
ethernets:
  nic0:
    match:
      name: "en*"
    dhcp4: false
    addresses:
      - 192.168.1.101/24
    routes:
      - to: default
        via: 192.168.1.1
    nameservers:
      addresses: [1.1.1.1, 8.8.8.8]
```

(`match: name: "en*"` avoids guessing the interface name inside the VM.)

**4.5 Create the disk and the VM**

```bash
sudo qemu-img create -f qcow2 -F qcow2 \
  -b /var/lib/libvirt/images/noble-base.img \
  /var/lib/libvirt/images/vm-control.qcow2 30G

sudo virt-install \
  --name vm-control \
  --memory 4096 --vcpus 2 \
  --import \
  --osinfo generic \
  --disk path=/var/lib/libvirt/images/vm-control.qcow2,bus=virtio \
  --network bridge=br0,model=virtio \
  --graphics none \
  --noautoconsole \
  --cloud-init user-data=$HOME/vm-config/user-data,meta-data=$HOME/vm-config/meta-data-vm-control,network-config=$HOME/vm-config/network-config-vm-control
```

Repeat for `vm-worker-1` (192.168.1.102) and `vm-worker-2` (192.168.1.103), each with its own disk, `--name`, `meta-data` and `network-config`.

**4.6 Verify**

Give it a minute for first boot, then from the laptop:

```bash
ssh <your-user>@192.168.1.101
hostname           # vm-control
ip -br addr        # 192.168.1.101
```

Useful commands:

```bash
virsh list --all
virsh console vm-control          # detach with Ctrl-]
virsh shutdown vm-control
virsh autostart vm-control        # start automatically when the host boots (do this for all three)
```

If `virt-install` rejects the `network-config=` option, your version is older. Leave that option out, boot with DHCP, and set the static IP afterwards by editing `/etc/netplan/*.yaml` inside the VM (this is the netplan step from the Tier 1 guide), or reserve the VM's MAC in your router.

**4.7 Wipe and recreate is the point**

Because the disks are overlays, you can throw a VM away and rebuild it in a minute:

```bash
virsh destroy vm-control; virsh undefine vm-control --remove-all-storage
```

Then repeat 4.5. Keep your `~/vm-config` folder in Git (without private keys); it's your infrastructure-as-code.

---

### Phase 5: Snapshots (your safety net)

Shut a VM down, snapshot it, break things, roll back:

```bash
virsh shutdown vm-control
virsh snapshot-create-as vm-control --name clean-os --description "Fresh cloud-init boot"
virsh snapshot-list vm-control

virsh start vm-control
# ... experiment, break something ...

virsh shutdown vm-control
virsh snapshot-revert vm-control clean-os
virsh start vm-control
```

Take a snapshot of all three VMs after a clean OS boot (`clean-os`) and again after k3s is up (`k3s-ready`). Snapshots take disk space as the VM changes, so delete old ones you no longer need (`virsh snapshot-delete`).

> Snapshots are not backups. They live on the same disk as the VM. See "Production gaps".

---

### Phase 6: Vault on the host (used in Tier 2)

You can do this now or when you reach Tier 2. Vault runs as a normal systemd service on the Debian host, **not in Docker**. Docker on the same host as libvirt bridges is a known source of trouble: Docker's firewall rules can cut off bridged VMs from the network. Running Vault natively avoids that.

The install steps are in the Tier 2 guide (Phase 1). The host's IP, `192.168.1.100`, is the Vault address used throughout.

---

### Phase 7: Set up the laptop workstation (WSL2)

**7.1 Limit WSL2's memory**

Create `C:\Users\<you>\.wslconfig`:

```
[wsl2]
memory=6GB
processors=6
```

Then in PowerShell: `wsl --shutdown`, and reopen your WSL terminal.

**7.2 Install the tools inside WSL2 (Ubuntu)**

Install `kubectl`, `helm`, the `argocd` CLI, the `linkerd` CLI (Tier 3) and the `vault` CLI (Tier 2) with the commands in each tier's prerequisites section. Add `git` and `jq`:

```bash
sudo apt update && sudo apt install -y git jq curl
```

**7.3 Reach the cluster from WSL2**

WSL2 can reach LAN addresses like `192.168.1.101`. Once Tier 1 is running, copy the k3s kubeconfig to `~/.kube/homelab.yaml` as described there and `export KUBECONFIG=~/.kube/homelab.yaml`.

Ports you forward with `kubectl port-forward` appear on `localhost` in WSL2, and normally in your Windows browser as well.

**7.4 Optional: Tailscale**

To reach the lab from outside your home, install Tailscale on the Debian host and on the laptop:

```bash
# On the Debian host
curl -fsSL https://tailscale.com/install.sh | sh
sudo tailscale up
```

Install the Windows client on the laptop and sign in with the same account.

---

## 4. Troubleshooting

| Problem | Solution |
|---|---|
| Host has no network after the bridge change | Use the console; restore `/etc/network/interfaces.bak` and reboot |
| `br0` has no IP | Check `bridge_ports` uses the right NIC name; check the cable; `sudo systemctl restart networking` from the console |
| VM boots but isn't reachable | `virsh console <vm>` and check `ip a`; confirm `--network bridge=br0`; confirm the IP isn't already in use on your LAN |
| VM can reach the internet but not the host (or the reverse) | Make sure the host's IP is on `br0`, not on the physical NIC |
| `virt-install` permission errors | Make sure you re-logged in after `adduser` to the `libvirt` group; use `sudo` for paths under `/var/lib/libvirt/images` |
| cloud-init didn't apply | `virsh console <vm>`; inside: `sudo cloud-init status --long` and `sudo less /var/log/cloud-init.log`. Cloud-init runs once per `instance-id`; change it in `meta-data` for a re-run on a new VM |
| Cockpit shows no VMs | `sudo apt install cockpit-machines`; check you're in the `libvirt` group |
| VMs lose network after installing Docker on the host | Don't run Docker on this host. Run Docker inside a VM instead, or use Podman |
| Host runs out of memory | `free -h` on the host; shrink one VM (`virsh setmaxmem` / `virsh setmem` while shut off) or close Cockpit tabs |

### Debug commands

```bash
virsh list --all
virsh dominfo vm-control
virsh domifaddr vm-control        # needs the guest agent
ip -br addr; brctl show
journalctl -u libvirtd --no-pager | tail -50
```

---

## 5. CV Deliverables Checklist

- [ ] Debian headless host reachable by SSH key only, Cockpit working
- [ ] `br0` bridge documented, with all VMs on real LAN IPs
- [ ] Three VMs created from cloud-init files stored in Git
- [ ] Snapshot and rollback demo documented (screenshot or short capture of break → revert)
- [ ] IP plan and architecture diagram in the README
- [ ] "Production gaps" section in the README

---

## 6. "Production Gaps" (what to say in interviews)

- **Single host:** one desktop is a single point of failure. Production spreads nodes across hosts and racks.
- **No backups:** snapshots live on the same SSD as the VMs. Production needs off-host backups.
- **Flat network:** the VMs, the host and your other devices share one LAN. Production uses VLANs or separate subnets and firewalls between them.
- **No host monitoring or alerting:** no Prometheus on the host, no disk-full or temperature alerts.
- **Hypervisor and Vault share a machine:** a compromise of the host exposes Vault. Production separates them.
- **Manual host build:** Debian was installed by hand. Production would automate this (preseed, Ansible).
- **No resource isolation guarantees:** a runaway VM can starve others. Production sets CPU and memory limits and quotas.

---

## 7. How this feeds the other tiers

- **Tier 1:** the cluster lives on the three VMs. Skip the VM provisioning phase there; start at "Bootstrap k3s".
- **Tier 2:** Vault runs on the host at `192.168.1.100:8200`.
- **Tier 3:** watch memory closely; Linkerd + Prometheus + Flagger are the heaviest additions.

---

## 8. Bonus: VMs as code with Terraform

Once you're comfortable, replace the manual `virt-install` commands with the Terraform libvirt provider: one `terraform apply` creates the three VMs from the same cloud-init files. It pairs well with Tier 2's "Vault as code" and gives you a talking point: "from bare metal to a GitOps cluster, everything is reproducible from Git".

---

## 9. Resources

- Debian: https://www.debian.org/releases/stable/installmanual
- Debian wiki, bridge network connections: https://wiki.debian.org/BridgeNetworkConnections
- Debian wiki, KVM: https://wiki.debian.org/KVM
- libvirt networking handbook (bridged network): https://jamielinux.com/docs/libvirt-networking-handbook/bridged-network.html
- Ubuntu, launch cloud images with libvirt: https://ubuntu.com/docs/public-images/public-images-how-to/launch-with-libvirt/
- cloud-init docs: https://docs.cloud-init.io
- Cockpit: https://cockpit-project.org
- Tailscale: https://tailscale.com/kb
