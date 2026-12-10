#!/usr/bin/env bash
# Create vm-gpu (Tier 4) from the Ubuntu cloud image, with the GTX 1660 passed
# through. Run ON homelab-host as a user with sudo. Review every step first:
# this creates a disk and a domain.
#
#   bash Scripts/create-vm-gpu.sh
#   GPU_PREFIX=pci_0000_01_00_ MEMORY=4096 bash Scripts/create-vm-gpu.sh
#
# Prerequisites:
#   - VT-d on and `intel_iommu=on iommu=pt` (Tier 4, 3.1-3.2), reboot done
#   - the GPU functions bound to vfio-pci (Tier 4, 3.3), reboot done
#   - vm-worker-1/2 shrunk to 2.5 GB, so this 3 GB fits (Tier 4, 3.4)
#   - br0 up, libvirt installed, LIBVIRT_DEFAULT_URI=qemu:///system
#   - ~/vm-config/{user-data,meta-data-vm-gpu,network-config-vm-gpu}
set -euo pipefail

VM=vm-gpu
VM_IP="${VM_IP:-192.168.1.104}"
MEMORY="${MEMORY:-3072}"
VCPUS="${VCPUS:-3}"
DISK_SIZE="${DISK_SIZE:-40G}"
GPU_PREFIX="${GPU_PREFIX:-pci_0000_01_00_}"
IMAGE_DIR="${IMAGE_DIR:-/var/lib/libvirt/images}"
VM_CONFIG_DIR="${VM_CONFIG_DIR:-$HOME/vm-config}"
BASE_IMAGE="$IMAGE_DIR/noble-base.img"
DISK="$IMAGE_DIR/$VM.qcow2"

die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
log() { printf '\n==> %s\n' "$*"; }

log "Pre-flight"
for f in user-data "meta-data-$VM" "network-config-$VM"; do
  [[ -f "$VM_CONFIG_DIR/$f" ]] || die "missing $VM_CONFIG_DIR/$f"
done
command -v virt-install >/dev/null 2>&1 || die "virt-install not found (apt install virtinst)."
for cmd in virsh qemu-img ping; do
  command -v "$cmd" >/dev/null 2>&1 || die "$cmd not found."
done
[[ -d /usr/share/OVMF ]] || die "UEFI firmware missing (apt install ovmf)."

if virsh dominfo "$VM" >/dev/null 2>&1; then
  echo "$VM already exists; nothing to do. To rebuild it: virsh undefine $VM --nvram"
  exit 0
fi

if ping -c 1 -W 1 "$VM_IP" >/dev/null 2>&1; then
  die "$VM_IP answers already; pick a free address or VM_IP=<other>."
fi

mapfile -t GPU_FUNCS < <(virsh nodedev-list | grep "^${GPU_PREFIX}")
if (( ${#GPU_FUNCS[@]} == 0 )); then
  die "No PCI devices matching ${GPU_PREFIX}*. Check 'virsh nodedev-list | grep pci'."
fi
printf 'GPU functions: %s\n' "${GPU_FUNCS[*]}"

available_mb=$(awk '/MemAvailable/ {print int($2/1024)}' /proc/meminfo)
if (( available_mb < MEMORY + 1024 )); then
  echo "WARNING: only ${available_mb} MiB of host memory is available for a ${MEMORY} MiB VM."
fi

log "Base image"
sudo mkdir -p "$IMAGE_DIR"
if [[ ! -f "$BASE_IMAGE" ]]; then
  sudo wget https://cloud-images.ubuntu.com/noble/current/noble-server-cloudimg-amd64.img -O "$BASE_IMAGE"
fi

log "Overlay disk ($DISK_SIZE)"
if [[ ! -f "$DISK" ]]; then
  sudo qemu-img create -f qcow2 -F qcow2 -b "$BASE_IMAGE" "$DISK" "$DISK_SIZE"
fi

log "Creating $VM ($MEMORY MiB, $VCPUS vCPU, IP $VM_IP)"
host_device_args=()
for func in "${GPU_FUNCS[@]}"; do
  host_device_args+=(--host-device "$func")
done

sudo virt-install \
  --connect qemu:///system \
  --name "$VM" \
  --memory "$MEMORY" --vcpus "$VCPUS" \
  --import \
  --osinfo generic \
  --machine q35 --boot uefi \
  --cpu host-passthrough \
  --disk path="$DISK",bus=virtio \
  --network bridge=br0,model=virtio \
  "${host_device_args[@]}" \
  --graphics none \
  --noautoconsole \
  --cloud-init user-data="$VM_CONFIG_DIR/user-data",meta-data="$VM_CONFIG_DIR/meta-data-$VM",network-config="$VM_CONFIG_DIR/network-config-$VM"

virsh autostart "$VM" >/dev/null

cat <<EOF

$VM is starting. Next steps (Tier 4, section 4):
  1. ssh chief@$VM_IP                      # cloud-init needs a minute
  2. inside the VM: sudo bash gpu-node-setup.sh   (copy it over first)
  3. on vm-control: kubectl label node $VM gpu=nvidia
     kubectl taint node $VM nvidia.com/gpu=present:NoSchedule
  4. check: bash Scripts/verify-tier4.sh

If the domain refuses to start with "device busy", a host driver still holds the
card: Tier 4, 3.3 (blacklist nouveau, bind vfio-pci).
EOF
