# Tier 0 Build Log: Homelab Host

A running record of what I actually did on the host, what went wrong, and why. Add to it as I go. Notes like these become the "lessons learned" and "production gaps" sections of the README.

Last updated: 2026-12-03

---

## 1. Environment

| Item | Value |
|---|---|
| Host machine | Desktop, Intel Core i5-8400 (6 cores / 12 threads), 16 GB RAM, 256 GB SSD |
| Motherboard | ASUS PRIME H310M-K |
| Host OS | Debian 13 (trixie), headless, kernel 6.12 |
| Host user | `chief` |
| Network manager | `ifupdown` (`/etc/network/interfaces`) |
| Physical NIC | `enp3s0` (MAC `4c:ed:fb:c2:e1:aa`) |
| Bridge | `br0` (MAC now pinned to NIC MAC `4c:ed:fb:c2:e1:aa` via `bridge_hw`; original random MAC was `2a:72:13:10:55:37`) |
| Host IP (via DHCP on `br0`) | `192.168.1.124` (after pinning br0 MAC to the NIC MAC; router reservation still pending) |
| Workstation | Laptop, Windows 11 + WSL2 (Ryzen 9 HX, 16 GB) |

Planned VMs (Ubuntu 24.04 cloud image, 2 vCPU, 4 GB RAM, 30 GB thin disk each; the two
workers were later shrunk to 2.5 GB in Tier 4 to make room for `vm-gpu`):

| VM | IP | Role |
|---|---|---|
| `vm-control` | 192.168.1.101 | k3s server |
| `vm-worker-1` | 192.168.1.102 | k3s agent |
| `vm-worker-2` | 192.168.1.103 | k3s agent |

(Check these IPs are outside the router's DHCP pool, or reserved.)

---

## 2. Status

- [x] Debian installed (headless)
- [x] SSH from the laptop with key login
- [x] `sudo` working for `chief`
- [x] Bridge `br0` created and working
- [x] Hardware virtualization (VT-x) enabled in BIOS, `kvm-ok` passes
- [x] libvirt installed, `virsh list --all` works
- [x] `LIBVIRT_DEFAULT_URI=qemu:///system` set in `~/.bashrc` and verified (`virsh uri`)
- [x] `/etc/hosts` updated so `sudo` no longer warns about `homelab-host`
- [x] Cockpit packages installed (cockpit 337, cockpit-machines 332); reachability on :9090 not yet verified at this point in the log
- [x] Base packages installed (curl, git, htop, vim, bat; wget already present)
- [x] Hostname set to `homelab-host`
- [ ] Router DHCP reservation for the host (MAC now pinned, so reservation can target `4c:ed:fb:c2:e1:aa`)
- [x] `br0` MAC pinned to the NIC MAC (`bridge_hw 4c:ed:fb:c2:e1:aa`) so DHCP consistently assigns `192.168.1.124`
- [x] Ubuntu cloud image downloaded (`noble-base.img`, 593 MB)
- [x] `vm-control` created and reachable by SSH (SSH failed on the first boot — see 3.7; re-verified working at the start of Tier 1)
- [x] First snapshot (`clean-os`) on all three VMs (shutoff state)
- [x] `vm-worker-1`, `vm-worker-2` created; SSH verified on both
- [x] Autostart enabled on all VMs
- [x] cloud-init files committed to Git (in `Configs/vm-config/`)
- [ ] WSL2 memory limit (`.wslconfig`)
- [x] Optional: Tailscale (installed on the host in Tier 1)
- [ ] Optional: Terraform version of the VM setup

---

## 3. What I did, in order

### 3.1 Install Debian and SSH in

- Installed Debian 13 netinst, no desktop, SSH server selected.
- First SSH connection from WSL2 asked me to accept the host key fingerprint. That is normal for the first connection.
- `ssh-copy-id` reported the key was already on the server, and login no longer asked for a password.

### 3.2 Fix `sudo`

**Symptom:** `chief is not in the sudoers file`. Plain `su` then failed with `usermod: command not found`.

**Cause:** I set a root password during the install. Debian only gives the first user `sudo` rights when the root password is left empty. `su` without `-` keeps the normal user's PATH, which doesn't include `/usr/sbin`, where `usermod` lives.

**Fix (as root):**

```bash
apt install -y sudo
/usr/sbin/usermod -aG sudo chief
# then log out completely and back in
sudo whoami      # prints: root
```

**Lesson:** use `su -` (with the dash) to get root's full environment. Group changes only apply after a new login.

### 3.3 Create the bridge `br0`

Checked how networking was managed before changing anything:

```bash
ip -br link
ip -br addr
cat /etc/network/interfaces
systemctl is-active NetworkManager systemd-networkd networking
```

Result: `ifupdown` was in charge (`networking` active, NetworkManager and systemd-networkd inactive), NIC name `enp3s0`.

Backed up the config and replaced the NIC section:

```bash
sudo cp /etc/network/interfaces /etc/network/interfaces.bak
```

```
auto lo
iface lo inet loopback

auto enp3s0
iface enp3s0 inet manual

auto br0
iface br0 inet dhcp
    bridge_ports enp3s0
    bridge_hw 4c:ed:fb:c2:e1:aa
    bridge_stp off
    bridge_fd 0
    bridge_maxwait 0
```

Applied with `sudo reboot`. After the reboot, `enp3s0` showed `master br0` and `br0` held the IP.

**Surprise 1: the IP changed** from `.124` to `.227`. `br0` got its own MAC address (`2a:72:...`), not the NIC's, so the router treated it as a new device. `ssh` to the old IP returned "No route to host".

**Surprise 2: `brctl` wasn't installed** (the earlier `apt install bridge-utils` had failed because sudo wasn't set up yet). The bridge worked anyway, because current `ifupdown` configures bridges with `iproute2`. Use `bridge link` instead of `brctl show`.

**Lessons:**
- Reserve the DHCP address for the MAC that `br0` actually uses (`ip link show br0`), or pin the bridge to the NIC's MAC by adding `bridge_hw 4c:ed:fb:c2:e1:aa` under `bridge_ports`. **Applied:** `bridge_hw 4c:ed:fb:c2:e1:aa` added so DHCP assigns `.124` consistently; router reservation still pending.
- Always keep a backup and a monitor connected when changing network config. Recovery: `sudo cp /etc/network/interfaces.bak /etc/network/interfaces && sudo reboot`.

Checks:

```bash
bridge link
ip -br addr show br0
ping -c 3 1.1.1.1
```

### 3.4 Enable hardware virtualization

**Symptom:** `egrep -c '(vmx|svm)' /proc/cpuinfo` printed `0`, and `kvm-ok` said the CPU doesn't support KVM extensions. The `lscpu` output had no "Virtualization" line.

**Diagnosis:**
- `systemd-detect-virt` printed `none`, so this is real hardware, not a VM.
- The i5-8400 does support VT-x, so the cause had to be the BIOS.

**Fix:** BIOS (press `F2`) → `F7` for Advanced Mode → Advanced → CPU Configuration → **Intel (VMX) Virtualization Technology = Enabled** → `F10` to save.

**Result:** the flag count is now 12 (6 cores × 2 threads) and `kvm-ok` says "KVM acceleration can be used".

**Lesson:** always check this before installing libvirt. Without KVM, VMs run in slow software emulation, and everything looks fine until it's painfully slow.

### 3.5 Install libvirt

```bash
sudo apt install -y qemu-system-x86 qemu-utils libvirt-daemon-system libvirt-clients virtinst
sudo adduser chief libvirt
sudo adduser chief kvm
# log out and back in
virsh list --all          # empty table, no errors
systemctl is-active libvirtd   # active
```

**Note:** a normal user's `virsh` can silently connect to a separate per-user instance (`qemu:///session`) that can't use `br0`. Point it at the system instance:

```bash
echo 'export LIBVIRT_DEFAULT_URI=qemu:///system' >> ~/.bashrc
source ~/.bashrc
virsh uri      # should print qemu:///system
```

---

### 3.6 Base packages, hostname, Cockpit (Phase 1.4 / 3.3)

Ran the Phase 1.4 commands:

```bash
sudo apt update && sudo apt upgrade -y        # everything already up to date
sudo apt install -y curl wget git vim htop    # installed curl, git, htop, vim (wget present)
sudo hostnamectl set-hostname homelab-host
```

Then confirmed Cockpit was already present:

```bash
sudo apt install -y cockpit cockpit-machines   # already newest (cockpit 337, cockpit-machines 332)
```

**Side effect (resolved):** setting the hostname made `sudo` print `unable to resolve host homelab-host: No address associated with hostname`. Fixed mid-session with `sudo sed -i 's/^127\.0\.1\.1.*/127.0.1.1\thomelab-host/' /etc/hosts`; `sudo whoami` then printed `root` with no warning.

### 3.7 VMs from cloud-init (Phase 4)

Downloaded the base image and built all three VMs from the cloud-init files in `~/vm-config`:

```bash
cd /var/lib/libvirt/images
sudo wget https://cloud-images.ubuntu.com/noble/current/noble-server-cloudimg-amd64.img -O noble-base.img   # 593 MB

# per VM (vm-control example; workers looped):
sudo qemu-img create -f qcow2 -F qcow2 -b /var/lib/libvirt/images/noble-base.img /var/lib/libvirt/images/vm-control.qcow2 30G
sudo virt-install --connect qemu:///system --name vm-control --memory 4096 --vcpus 2 --import \
  --osinfo generic --disk path=/var/lib/libvirt/images/vm-control.qcow2,bus=virtio \
  --network bridge=br0,model=virtio --graphics none --noautoconsole \
  --cloud-init user-data=$HOME/vm-config/user-data,meta-data=$HOME/vm-config/meta-data-vm-control,network-config=$HOME/vm-config/network-config-vm-control
```

- `LIBVIRT_DEFAULT_URI` was not yet in the shell, so `--connect qemu:///system` was passed explicitly; then `echo 'export LIBVIRT_DEFAULT_URI=qemu:///system' >> ~/.bashrc` + `source`.
- `user-data` uses `name: chief` with the laptop's SSH public key and installs qemu-guest-agent, curl, git, vim, htop.
- Static IPs: `.101` (control), `.102` (worker-1), `.103` (worker-2); gateway `.1`.
- Autostart enabled on all three VMs.
- `clean-os` snapshot taken on all three in **shutoff** state (first attempt on `vm-control` was taken while running and was deleted/recreated shutoff):

```bash
for vm in vm-control vm-worker-1 vm-worker-2; do virsh shutdown "$vm"; done
# wait until all report "shut off"
for vm in vm-control vm-worker-1 vm-worker-2; do
  virsh snapshot-delete "$vm" clean-os 2>/dev/null || true
  virsh snapshot-create-as "$vm" --name clean-os --description "Fresh cloud-init boot"
done
for vm in vm-control vm-worker-1 vm-worker-2; do virsh start "$vm"; done
```

- Full reproducible sequence (download -> disks -> VMs -> autostart -> snapshot -> start) is stored in `Scripts/create-vms.sh`.

**Verification:**
- `vm-worker-1` (`.102`) and `vm-worker-2` (`.103`): SSH login works, `hostname` correct, ~3.8 GB RAM, ~28 GB disk.
- `vm-control` (`.101`): responds to ping but SSH returned `Permission denied (publickey)` on the first boot. Likely cloud-init user-data not yet applied at that moment (or a stale instance-id). The disk was rebuilt and snapshot recreated; **not re-tested after rebuild** — verify before Tier 1 (it worked when Tier 1 began, see the Tier 1 log §3.1).

**Notes:**
- Host `ip route` now reports src `192.168.1.124` (earlier recorded `.227`); confirm before router reservation.
- Installed `bat` (batcat) as a convenience tool.

---

## 4. Next steps

1. Reserve the host IP in the router (Cockpit itself was already installed above).
2. Create `vm-control` by hand:
   - Download the Ubuntu 24.04 cloud image to `/var/lib/libvirt/images/noble-base.img`.
   - Write `user-data`, `meta-data-vm-control` and `network-config-vm-control` in `~/vm-config`.
   - `qemu-img create` a 30 GB overlay disk, then `virt-install --import --cloud-init ...` with `--network bridge=br0`.
   - Check: ping `192.168.1.101`, SSH in, `hostname` prints `vm-control`.
3. `virsh autostart vm-control`, shut it down, take the first snapshot:
   `virsh snapshot-create-as vm-control --name clean-os`
4. Repeat for the two workers.

---

## 5. Useful commands (reference)

```bash
# VMs
virsh list --all
virsh start|shutdown|destroy <vm>
virsh console <vm>                 # detach with Ctrl-]
virsh autostart <vm>
virsh undefine <vm> --remove-all-storage

# Snapshots (shut the VM down first)
virsh snapshot-create-as <vm> --name <name> --description "<text>"
virsh snapshot-list <vm>
virsh snapshot-revert <vm> <name>

# Network
ip -br addr
bridge link
ip route | grep default

# Host health
free -h
df -h
journalctl -u libvirtd --no-pager | tail -50
```

---

## 6. Open items and questions

- Router reservation not done yet. Confirm the MAC that `br0` uses survives a reboot.
- Confirm the three VM IPs (`.101` to `.103`) are outside the DHCP pool.
- Host IP finalized as `192.168.1.124` (MAC pinned); IP plan updated across `Setup/` guides and `AGENTS.md`.
- Cockpit reachability on `https://<host-ip>:9090` not yet verified from the laptop.
- `vm-control` SSH failed on first boot with `Permission denied (publickey)` even though `.102`/`.103` work with the same `user-data` key. Rebuilt via snapshot; re-tested OK at the start of Tier 1.
- Host `ip route` now reports src `192.168.1.124` (earlier build recorded `.227`). `br0` MAC pinned to the NIC MAC (`bridge_hw 4c:ed:fb:c2:e1:aa`) so DHCP consistently assigns `.124`; reboot/re-verify, then reserve that IP/MAC in the router.
- cloud-init files now stored in `Configs/vm-config/`; full VM bootstrap sequence in `Scripts/create-vms.sh`. Both are committed now.

---

## 7. Mistakes and lessons log

Add one entry per problem: what happened, why, and how I fixed it.

| Date | Problem | Cause | Fix |
|---|---|---|---|
| 2026-12-03 | `chief is not in the sudoers file` | Root password set during install | Installed `sudo`, `usermod -aG sudo chief` as root, logged in again |
| 2026-12-03 | `usermod: command not found` as root | `su` without `-` keeps the user's PATH | Used `su -` or `/usr/sbin/usermod` |
| 2026-12-03 | "No route to host" after the bridge | `br0` got a new MAC, so the router assigned a new IP | Found the new IP with `ip a`; reserve it in the router |
| 2026-12-03 | `brctl: command not found` | `bridge-utils` was never installed | Not needed; use `bridge link` |
| 2026-12-03 | `kvm-ok`: no KVM extensions | VT-x disabled in BIOS | Enabled Intel (VMX) Virtualization Technology in the ASUS BIOS |
| 2026-12-03 | `sudo: unable to resolve host homelab-host` | Hostname changed but `/etc/hosts` still maps the old name | Fixed with `sudo sed -i 's/^127\.0\.1\.1.*/127.0.1.1\thomelab-host/' /etc/hosts` |
| 2026-12-03 | `vm-control` SSH `Permission denied (publickey)` | First boot: cloud-init user-data not applied (or stale instance-id) before SSH attempt; `.102`/`.103` with identical `user-data` work | Rebuilt disk + snapshot; re-test SSH after rebuild before Tier 1 |
| 2026-12-03 | `clean-os` snapshot created while VM running | Ran `snapshot-create-as` before `shutdown` finished | Deleted and recreated in shutoff state; always shut down first |
| 2026-12-03 | Host IP drifted `.124` → `.227` after bridging | `br0` got a random MAC, so router treated it as a new device | Added `bridge_hw 4c:ed:fb:c2:e1:aa` under `bridge_ports enp3s0` to pin `br0` to the NIC MAC; reboot and re-verify, then reserve in router |

---

## 8. Production gaps (for the README)

- **Single host:** one desktop is a single point of failure.
- **No backups:** snapshots live on the same SSD as the VMs.
- **Flat network:** the host, VMs and my other devices share one LAN, with no VLANs or segmentation.
- **Manual host build:** Debian was installed by hand. Production would automate it (preseed, Ansible).
- **No host monitoring or alerting.**
- **Hypervisor and Vault on the same machine** (Tier 2): compromising the host exposes both.
