#!/usr/bin/env bash
set -euo pipefail

VM_NAME="${VM_NAME:-win11-dev}"
LIBVIRT_URI="${LIBVIRT_URI:-qemu:///system}"
LIBVIRT_IMAGE_DIR="${LIBVIRT_IMAGE_DIR:-/var/lib/libvirt/images}"
FORCE="${FORCE:-0}"

if ! command -v virsh >/dev/null 2>&1; then
  echo "Error: virsh is required." >&2
  exit 1
fi

if ! virsh --connect "$LIBVIRT_URI" dominfo "$VM_NAME" >/dev/null 2>&1; then
  echo "Nothing to purge: VM '$VM_NAME' is not defined in '$LIBVIRT_URI'."
  exit 0
fi

# Resolve the actual OS qcow2 disk path from domain XML before undefining.
DISK_PATH="$(virsh --connect "$LIBVIRT_URI" dumpxml "$VM_NAME" | python3 -c '
import sys, xml.etree.ElementTree as ET
root = ET.fromstring(sys.stdin.read())
for disk in root.findall("./devices/disk"):
    if disk.get("device") == "disk":
        src = disk.find("source")
        if src is not None and src.get("file"):
            print(src.get("file"))
            break
')"

if [[ -n "$DISK_PATH" ]]; then
  case "$DISK_PATH" in
    "${LIBVIRT_IMAGE_DIR}/"*.qcow2) ;;
    *)
      echo "Error: Refusing to delete unmanaged disk path '$DISK_PATH' (expected under '${LIBVIRT_IMAGE_DIR}/' with .qcow2 extension)." >&2
      exit 1
      ;;
  esac
fi

if [[ "$FORCE" != "1" ]]; then
  echo "This will permanently undefine VM '$VM_NAME', its NVRAM/snapshots, and delete:"
  echo "  ${DISK_PATH:-<no managed qcow2 disk found>}"
  echo "(ISOs in .local/ and SHARED_DIR will NOT be deleted.)"
  read -r -p "Continue? [y/N] " reply
  case "$reply" in
    [yY]|[yY][eE][sS]) ;;
    *)
      echo "Aborted."
      exit 1
      ;;
  esac
fi

STATE="$(virsh --connect "$LIBVIRT_URI" domstate "$VM_NAME" 2>/dev/null || echo unknown)"
if [[ "$STATE" == "running" || "$STATE" == "paused" ]]; then
  virsh --connect "$LIBVIRT_URI" destroy "$VM_NAME"
fi

virsh --connect "$LIBVIRT_URI" undefine "$VM_NAME" --nvram --snapshots-metadata

if [[ -n "$DISK_PATH" && -f "$DISK_PATH" ]]; then
  rm -f -- "$DISK_PATH"
  echo "Deleted OS disk: $DISK_PATH"
fi

echo "Purged VM '$VM_NAME' cleanly."
