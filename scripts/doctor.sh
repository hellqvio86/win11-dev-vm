#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd -- "${SCRIPT_DIR}/.." && pwd)"

VM_NAME="${VM_NAME:-win11-dev}"
VM_NETWORK="${VM_NETWORK:-default}"
LIBVIRT_URI="${LIBVIRT_URI:-qemu:///system}"
LIBVIRT_IMAGE_DIR="${LIBVIRT_IMAGE_DIR:-/var/lib/libvirt/images}"
OVMF_DIR="${OVMF_DIR:-/usr/share/edk2/ovmf}"

echo "=== win11-dev-vm doctor ==="

for cmd in virsh virt-install virt-manager swtpm xorriso python3 curl ssh; do
  if command -v "$cmd" >/dev/null 2>&1; then
    echo "  [OK]   command: $cmd ($(command -v "$cmd"))"
  else
    echo "  [MISS] command: $cmd"
  fi
done

if command -v swtpm >/dev/null 2>&1; then
  echo "  [INFO] swtpm version: $(swtpm --version 2>/dev/null | head -n 1 || echo unknown)"
fi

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

nested_state="unknown"
for mod_param in /sys/module/kvm_intel/parameters/nested /sys/module/kvm_amd/parameters/nested; do
  if [[ -r "$mod_param" ]]; then
    nested_state="$(cat "$mod_param" 2>/dev/null || echo unknown)"
    break
  fi
done
if [[ "$nested_state" == "Y" || "$nested_state" == "1" ]]; then
  echo "  [OK]   nested virtualization enabled ($nested_state)"
else
  echo "  [WARN] nested virtualization state: $nested_state (WSL2/Hyper-V inside guest requires nested=1/Y)"
fi

if virsh --connect "$LIBVIRT_URI" version >/dev/null 2>&1; then
  echo "  [OK]   libvirt ($LIBVIRT_URI) reachable"
  if virsh --connect "$LIBVIRT_URI" net-info "$VM_NETWORK" >/dev/null 2>&1; then
    net_active="$(virsh --connect "$LIBVIRT_URI" net-info "$VM_NETWORK" | awk -F: '/^Active:/ {gsub(/^[ \t]+/, "", $2); print $2}')"
    echo "  [OK]   libvirt network '$VM_NETWORK' (active: $net_active)"
    if virsh --connect "$LIBVIRT_URI" net-dumpxml "$VM_NETWORK" 2>/dev/null | grep -q "<dhcp>"; then
      echo "  [OK]   libvirt network '$VM_NETWORK' has DHCP configured"
    else
      echo "  [WARN] libvirt network '$VM_NETWORK' has no <dhcp> block (guest IP discovery may fail)"
    fi
  else
    echo "  [MISS] libvirt network '$VM_NETWORK' not found"
  fi
else
  echo "  [MISS] cannot connect to libvirt ($LIBVIRT_URI)"
fi

if [[ -d "$OVMF_DIR" ]]; then
  echo "  [OK]   OVMF firmware directory present ($OVMF_DIR)"
else
  echo "  [WARN] OVMF firmware directory not found ($OVMF_DIR)"
fi

if command -v getenforce >/dev/null 2>&1; then
  echo "  [INFO] SELinux mode: $(getenforce)"
fi

if command -v getfacl >/dev/null 2>&1; then
  if getfacl -p "$HOME" 2>/dev/null | grep -q "^user:qemu:--x"; then
    echo "  [OK]   qemu traverse ACL (--x) present on $HOME"
  else
    echo "  [INFO] qemu traverse ACL not set on $HOME (create-vm will attempt setfacl if ISOs live under \$HOME)"
  fi
fi

if [[ -d "$LIBVIRT_IMAGE_DIR" ]]; then
  echo "  [INFO] Free space in $LIBVIRT_IMAGE_DIR: $(df -h --output=avail "$LIBVIRT_IMAGE_DIR" | tail -n 1 | xargs)"
fi

for f in "${REPO_ROOT}/.local/Win11.iso" "${REPO_ROOT}/.local/virtio-win.iso" "${REPO_ROOT}/.local/unattend.iso"; do
  if [[ -f "$f" ]]; then
    echo "  [OK]   artifact present: $f ($(stat -c '%a %U:%G' "$f" 2>/dev/null || echo '?'))"
  else
    echo "  [INFO] artifact absent:  $f"
  fi
done
