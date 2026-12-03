#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd -- "${SCRIPT_DIR}/.." && pwd)"

VM_NAME="${VM_NAME:-win11-dev}"
VM_NETWORK="${VM_NETWORK:-default}"
LIBVIRT_URI="${LIBVIRT_URI:-qemu:///system}"
LIBVIRT_IMAGE_DIR="${LIBVIRT_IMAGE_DIR:-/var/lib/libvirt/images}"

echo "=== win11-dev-vm doctor ==="

for cmd in virsh virt-install virt-manager swtpm xorriso python3 curl ssh; do
  if command -v "$cmd" >/dev/null 2>&1; then
    echo "  [OK]   command: $cmd ($(command -v "$cmd"))"
  else
    echo "  [MISS] command: $cmd"
  fi
done

if command -v xfreerdp3 >/dev/null 2>&1 || command -v xfreerdp >/dev/null 2>&1; then
  echo "  [OK]   command: FreeRDP"
else
  echo "  [MISS] command: xfreerdp3 / xfreerdp"
fi

if [[ -e /dev/kvm && -r /dev/kvm && -w /dev/kvm ]]; then
  echo "  [OK]   /dev/kvm accessible"
else
  echo "  [MISS] /dev/kvm missing or inaccessible"
fi

if grep -qE '(vmx|svm)' /proc/cpuinfo 2>/dev/null; then
  echo "  [OK]   CPU hardware virtualization (vmx/svm)"
else
  echo "  [WARN] CPU hardware virtualization flags not detected"
fi

if virsh --connect "$LIBVIRT_URI" version >/dev/null 2>&1; then
  echo "  [OK]   libvirt ($LIBVIRT_URI) reachable"
  if virsh --connect "$LIBVIRT_URI" net-info "$VM_NETWORK" >/dev/null 2>&1; then
    net_active="$(virsh --connect "$LIBVIRT_URI" net-info "$VM_NETWORK" | awk -F: '/^Active:/ {gsub(/^[ \t]+/, "", $2); print $2}')"
    echo "  [OK]   libvirt network '$VM_NETWORK' (active: $net_active)"
  else
    echo "  [MISS] libvirt network '$VM_NETWORK' not found"
  fi
else
  echo "  [MISS] cannot connect to libvirt ($LIBVIRT_URI)"
fi

if [[ -d /usr/share/edk2/ovmf ]]; then
  echo "  [OK]   OVMF firmware directory present (/usr/share/edk2/ovmf)"
else
  echo "  [WARN] /usr/share/edk2/ovmf not found"
fi

if command -v getenforce >/dev/null 2>&1; then
  echo "  [INFO] SELinux mode: $(getenforce)"
fi

if [[ -d "$LIBVIRT_IMAGE_DIR" ]]; then
  echo "  [INFO] Free space in $LIBVIRT_IMAGE_DIR: $(df -h --output=avail "$LIBVIRT_IMAGE_DIR" | tail -n 1 | xargs)"
fi

for f in "${REPO_ROOT}/.local/Win11.iso" "${REPO_ROOT}/.local/virtio-win.iso" "${REPO_ROOT}/.local/unattend.iso"; do
  if [[ -f "$f" ]]; then
    echo "  [OK]   artifact present: $f"
  else
    echo "  [INFO] artifact absent:  $f"
  fi
done
