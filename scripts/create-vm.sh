#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd -- "${SCRIPT_DIR}/.." && pwd)"

DRY_RUN=0
PREFLIGHT_ONLY=0
for arg in "$@"; do
  case "$arg" in
    --dry-run) DRY_RUN=1 ;;
    --preflight-only) PREFLIGHT_ONLY=1 ;;
    -h|--help)
      echo "Usage: $(basename "$0") [--dry-run] [--preflight-only]"
      exit 0
      ;;
    *)
      echo "Error: Unknown option '$arg'" >&2
      exit 1
      ;;
  esac
done

VM_NAME="${VM_NAME:-win11-dev}"
VM_HOSTNAME="${VM_HOSTNAME:-$VM_NAME}"
VCPUS="${VCPUS:-8}"
RAM_MB="${RAM_MB:-16384}"
DISK_GB="${DISK_GB:-100}"
VM_NETWORK="${VM_NETWORK:-default}"
DISK_BUS="${DISK_BUS:-sata}"
VIDEO_MODEL="${VIDEO_MODEL:-virtio}"
LIBVIRT_URI="${LIBVIRT_URI:-qemu:///system}"
WIN11_ISO="${WIN11_ISO:-${REPO_ROOT}/.local/Win11.iso}"
VIRTIO_ISO="${VIRTIO_ISO:-${REPO_ROOT}/.local/virtio-win.iso}"
UNATTEND_ISO="${UNATTEND_ISO:-${REPO_ROOT}/.local/unattend.iso}"
ENABLE_MSDM="${ENABLE_MSDM:-0}"
MSDM_BIN="${MSDM_BIN:-/var/lib/libvirt/images/msdm-${VM_NAME}.bin}"
SHARED_DIR="${SHARED_DIR:-${HOME}/git/winbearable}"
AUTO_CONFIRM_BOOT="${AUTO_CONFIRM_BOOT:-1}"
LIBVIRT_IMAGE_DIR="${LIBVIRT_IMAGE_DIR:-/var/lib/libvirt/images}"

log_phase() {
  printf '[%s] [create-vm] %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$*"
}

is_pos_int() {
  [[ "$1" =~ ^[1-9][0-9]*$ ]]
}

# --- Preflight validation ---
if [[ ! "$VM_NAME" =~ ^[A-Za-z0-9._-]+$ ]]; then
  echo "Error: Invalid VM_NAME '$VM_NAME'." >&2
  exit 1
fi
if ! is_pos_int "$VCPUS" || (( VCPUS > 128 )); then
  echo "Error: VCPUS must be an integer between 1 and 128 (got: '$VCPUS')." >&2
  exit 1
fi
if ! is_pos_int "$RAM_MB" || (( RAM_MB < 4096 )); then
  echo "Error: RAM_MB must be an integer >= 4096 for Windows 11 (got: '$RAM_MB')." >&2
  exit 1
fi
if ! is_pos_int "$DISK_GB" || (( DISK_GB < 40 )); then
  echo "Error: DISK_GB must be an integer >= 40 for Windows 11 (got: '$DISK_GB')." >&2
  exit 1
fi

for cmd in virsh virt-install python3; do
  if ! command -v "$cmd" >/dev/null 2>&1; then
    echo "Error: Required command not found: $cmd (run 'make install-host')." >&2
    exit 1
  fi
done

if [[ ! -e /dev/kvm || ! -r /dev/kvm || ! -w /dev/kvm ]]; then
  echo "Error: /dev/kvm is missing or not read/write accessible. Check BIOS virtualization and 'kvm' group." >&2
  exit 1
fi

if ! virsh --connect "$LIBVIRT_URI" version >/dev/null 2>&1; then
  echo "Error: Cannot connect to libvirt at '$LIBVIRT_URI'. Ensure libvirtd is running and user is in 'libvirt' group." >&2
  exit 1
fi

if ! virsh --connect "$LIBVIRT_URI" net-info "$VM_NETWORK" >/dev/null 2>&1; then
  echo "Error: Libvirt network '$VM_NETWORK' does not exist." >&2
  exit 1
fi
NET_ACTIVE="$(virsh --connect "$LIBVIRT_URI" net-info "$VM_NETWORK" | awk -F: '/^Active:/ {gsub(/^[ \t]+/, "", $2); print $2}')"
if [[ "$NET_ACTIVE" != "yes" ]]; then
  echo "Error: Libvirt network '$VM_NETWORK' is not active. Start it with: virsh --connect $LIBVIRT_URI net-start $VM_NETWORK" >&2
  exit 1
fi

if virsh --connect "$LIBVIRT_URI" dominfo "$VM_NAME" >/dev/null 2>&1; then
  echo "Error: VM '$VM_NAME' already exists. Run 'make purge' first if you want to recreate it." >&2
  exit 1
fi

for req in "$WIN11_ISO" "$VIRTIO_ISO" "$UNATTEND_ISO"; do
  if [[ ! -f "$req" ]]; then
    echo "Error: Required ISO not found: $req" >&2
    exit 1
  fi
done

# Check host disk space for qcow2 image (if target directory exists)
if [[ -d "$LIBVIRT_IMAGE_DIR" ]]; then
  AVAIL_GB="$(df -BG --output=avail "$LIBVIRT_IMAGE_DIR" 2>/dev/null | tail -n 1 | tr -dc '0-9' || echo 0)"
  if [[ -n "$AVAIL_GB" && "$AVAIL_GB" -gt 0 && "$AVAIL_GB" -lt "$DISK_GB" ]]; then
    echo "Error: Insufficient free space in $LIBVIRT_IMAGE_DIR (${AVAIL_GB}G available, ${DISK_GB}G requested)." >&2
    exit 1
  fi
fi

# Ensure qemu user can traverse $HOME when ISOs live under $HOME
if [[ "$WIN11_ISO" == "${HOME}/"* || "$VIRTIO_ISO" == "${HOME}/"* || "$UNATTEND_ISO" == "${HOME}/"* ]]; then
  if command -v setfacl >/dev/null 2>&1; then
    if ! setfacl -m u:qemu:--x "$HOME" 2>/dev/null; then
      echo "Error: Failed to grant 'qemu' traverse ACL (--x) on $HOME. Run: setfacl -m u:qemu:--x \"$HOME\"" >&2
      exit 1
    fi
  fi
fi

SHARED_STATUS="disabled (SHARED_DIR not set or directory missing: $SHARED_DIR)"
if [[ -n "$SHARED_DIR" && -d "$SHARED_DIR" ]]; then
  SHARED_STATUS="enabled (virtiofs -> $SHARED_DIR)"
fi

MSDM_STATUS="disabled (opt-in via ENABLE_MSDM=1)"
if [[ "$ENABLE_MSDM" == "1" ]]; then
  if [[ ! -f "$MSDM_BIN" ]]; then
    echo "Error: ENABLE_MSDM=1 is set, but MSDM table not found at: $MSDM_BIN (run 'make extract-msdm')." >&2
    exit 1
  fi
  MSDM_STATUS="enabled ($MSDM_BIN + --sysinfo host)"
fi

log_phase "Configuration summary:"
echo "  VM Name:      $VM_NAME (guest hostname: $VM_HOSTNAME)"
echo "  Compute:      $VCPUS vCPUs, ${RAM_MB} MiB RAM, ${DISK_GB} GiB qcow2 ($DISK_BUS)"
echo "  Firmware/TPM: UEFI + Secure Boot, TPM 2.0 (swtpm), CPU host-passthrough"
echo "  Network:      $VM_NETWORK (virtio)"
echo "  Display:      SPICE + $VIDEO_MODEL"
echo "  Shared Dir:   $SHARED_STATUS"
echo "  OEM MSDM:     $MSDM_STATUS"

if (( PREFLIGHT_ONLY )); then
  log_phase "Preflight passed (--preflight-only). Exiting without creating VM."
  exit 0
fi

mkdir -p "${REPO_ROOT}/.local"
XML_OUT="${REPO_ROOT}/.local/${VM_NAME}.xml"

EXTRA_ARGS=(
  --connect "$LIBVIRT_URI"
  --name "$VM_NAME"
  --memory "$RAM_MB"
  --vcpus "$VCPUS"
  --cpu host-passthrough
  --machine q35
  --os-variant win11
  --boot "uefi,loader.secure=yes"
  --tpm "backend.type=emulator,backend.version=2.0,model=tpm-tis"
  # SATA (AHCI) is deliberate: Windows 11 WinPE includes native AHCI drivers and avoids 0x80070103 WinPE PnP failures.
  --disk "size=${DISK_GB},bus=${DISK_BUS},discard=unmap,format=qcow2,boot.order=1"
  --disk "path=${WIN11_ISO},device=cdrom,boot.order=2"
  --disk "path=${VIRTIO_ISO},device=cdrom"
  --disk "path=${UNATTEND_ISO},device=cdrom"
  --network "network=${VM_NETWORK},model=virtio"
  --graphics spice
  --video "$VIDEO_MODEL"
  --channel "unix,target.type=virtio,name=org.qemu.guest_agent.0"
  --memorybacking "source.type=memfd,access.mode=shared"
  --print-xml
)

if [[ -n "$SHARED_DIR" && -d "$SHARED_DIR" ]]; then
  EXTRA_ARGS+=(--filesystem "source=${SHARED_DIR},target=winbearable,accessmode=passthrough,driver.type=virtiofs")
fi

if [[ "$ENABLE_MSDM" == "1" ]]; then
  EXTRA_ARGS+=(--sysinfo host)
fi

if (( DRY_RUN )); then
  log_phase "Dry-run: generating domain XML without defining or starting VM..."
  virt-install "${EXTRA_ARGS[@]}" > "$XML_OUT"
  log_phase "Dry-run XML written to $XML_OUT."
  exit 0
fi

# --- Transactional provisioning with explicit recovery diagnostics ---
XML_CREATED=0
DOMAIN_DEFINED=0

on_error() {
  local rc=$?
  echo "Error: Provisioning '$VM_NAME' failed (exit code $rc)." >&2
  if (( XML_CREATED )); then
    echo "  Diagnostic XML preserved at: $XML_OUT" >&2
  fi
  if (( DOMAIN_DEFINED )); then
    echo "  Domain '$VM_NAME' was defined in libvirt before the failure." >&2
    echo "  To inspect:  virsh --connect $LIBVIRT_URI dumpxml $VM_NAME" >&2
    echo "  To clean up: make purge" >&2
  fi
  exit "$rc"
}
trap on_error ERR

log_phase "Generating libvirt domain XML..."
virt-install "${EXTRA_ARGS[@]}" > "$XML_OUT"
XML_CREATED=1

if [[ "$ENABLE_MSDM" == "1" ]]; then
  log_phase "Injecting opt-in OEM ACPI MSDM table passthrough from $MSDM_BIN..."
  python3 - "$XML_OUT" "$MSDM_BIN" <<'PYEOF'
import sys
import xml.etree.ElementTree as ET

xml_path, msdm_path = sys.argv[1], sys.argv[2]
QEMU_NS = "http://libvirt.org/schemas/domain/qemu/1.0"
ET.register_namespace("qemu", QEMU_NS)

tree = ET.parse(xml_path)
root = tree.getroot()
domains = [root] if root.tag == "domain" else root.findall("domain")
for dom in domains:
    cmd = ET.SubElement(dom, f"{{{QEMU_NS}}}commandline")
    arg1 = ET.SubElement(cmd, f"{{{QEMU_NS}}}arg")
    arg1.set("value", "-acpitable")
    arg2 = ET.SubElement(cmd, f"{{{QEMU_NS}}}arg")
    arg2.set("value", f"file={msdm_path}")

tree.write(xml_path, encoding="unicode", xml_declaration=True)
PYEOF
fi

log_phase "Defining domain '$VM_NAME'..."
virsh --connect "$LIBVIRT_URI" define "$XML_OUT"
DOMAIN_DEFINED=1

log_phase "Starting domain '$VM_NAME'..."
virsh --connect "$LIBVIRT_URI" start "$VM_NAME"

STATE="$(virsh --connect "$LIBVIRT_URI" domstate "$VM_NAME" 2>/dev/null || echo unknown)"
if [[ "$STATE" != "running" ]]; then
  echo "Error: Domain '$VM_NAME' failed to reach 'running' state (state: $STATE)." >&2
  exit 1
fi

if [[ "$AUTO_CONFIRM_BOOT" == "1" ]]; then
  log_phase "Sending KEY_ENTER to confirm UEFI CD/DVD boot prompt..."
  for _ in 1 2 3 4 5; do
    sleep 1
    if [[ "$(virsh --connect "$LIBVIRT_URI" domstate "$VM_NAME" 2>/dev/null || echo unknown)" != "running" ]]; then
      echo "Error: Domain '$VM_NAME' stopped unexpectedly during boot prompt." >&2
      exit 1
    fi
    virsh --connect "$LIBVIRT_URI" send-key "$VM_NAME" KEY_ENTER >/dev/null 2>&1 || true
  done
fi

log_phase "VM '$VM_NAME' is running. Open 'make gui' to monitor Windows 11 Setup."
