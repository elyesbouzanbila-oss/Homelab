#!/usr/bin/env bash
# Bootstrap the three Tier 0 VMs from the Ubuntu cloud image through clean-os snapshots.
#
# Run ON the Debian host as a user with sudo. Review every step before running:
# this creates disks/VMs and (re)creates the "clean-os" snapshot on each VM.
#
# Prerequisites:
#   - br0 bridge working, VT-x enabled, libvirt installed
#   - LIBVIRT_DEFAULT_URI=qemu:///system (export it or add to ~/.bashrc)
#   - ~/vm-config populated from Configs/vm-config/ in this repo
#   - SSH public key already placed in Configs/vm-config/user-data
set -euo pipefail

IMAGE_DIR="${IMAGE_DIR:-/var/lib/libvirt/images}"
VM_CONFIG_DIR="${VM_CONFIG_DIR:-$HOME/vm-config}"
BASE_IMAGE="$IMAGE_DIR/noble-base.img"

# 0. (One-time) make sudo resolve the new hostname
# echo "127.0.1.1 homelab-host" | sudo tee -a /etc/hosts

# 1. Download the base image once
sudo mkdir -p "$IMAGE_DIR"
if [[ ! -f "$BASE_IMAGE" ]]; then
  sudo wget https://cloud-images.ubuntu.com/noble/current/noble-server-cloudimg-amd64.img -O "$BASE_IMAGE"
fi

# 2. Sanity-check cloud-init files
for f in user-data \
         meta-data-vm-control network-config-vm-control \
         meta-data-vm-worker-1 network-config-vm-worker-1 \
         meta-data-vm-worker-2 network-config-vm-worker-2; do
  [[ -f "$VM_CONFIG_DIR/$f" ]] || { echo "missing $VM_CONFIG_DIR/$f"; exit 1; }
done

# 3. Create overlay disks + VMs
for vm in vm-control vm-worker-1 vm-worker-2; do
  disk="$IMAGE_DIR/$vm.qcow2"
  if [[ ! -f "$disk" ]]; then
    sudo qemu-img create -f qcow2 -F qcow2 -b "$BASE_IMAGE" "$disk" 30G
  fi
  if ! virsh dominfo "$vm" >/dev/null 2>&1; then
    sudo virt-install \
      --connect qemu:///system \
      --name "$vm" \
      --memory 4096 --vcpus 2 \
      --import \
      --osinfo generic \
      --disk path="$disk",bus=virtio \
      --network bridge=br0,model=virtio \
      --graphics none \
      --noautoconsole \
      --cloud-init user-data="$VM_CONFIG_DIR/user-data",meta-data="$VM_CONFIG_DIR/meta-data-$vm",network-config="$VM_CONFIG_DIR/network-config-$vm"
  fi
  virsh autostart "$vm"
done

# 4. Verify SSH (manual; uncomment when ready)
# for ip in 101 102 103; do ssh chief@192.168.1.$ip hostname; done

# 5. Snapshot in shutoff state
for vm in vm-control vm-worker-1 vm-worker-2; do
  virsh shutdown "$vm" || true
done
for vm in vm-control vm-worker-1 vm-worker-2; do
  while virsh domstate "$vm" 2>/dev/null | grep -q running; do sleep 2; done
done
for vm in vm-control vm-worker-1 vm-worker-2; do
  virsh snapshot-delete "$vm" clean-os 2>/dev/null || true
  virsh snapshot-create-as "$vm" --name clean-os --description "Fresh cloud-init boot"
done

# 6. Start everything back up
for vm in vm-control vm-worker-1 vm-worker-2; do
  virsh start "$vm"
done
