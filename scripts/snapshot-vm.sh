#!/usr/bin/env bash
set -euo pipefail

ACTION="${1:?Usage: snapshot-vm.sh <create|revert> [snapshot-name]}"
SNAPSHOT_NAME="${2:-clean-base}"
VM_NAME="${VM_NAME:-win11-dev}"
LIBVIRT_URI="${LIBVIRT_URI:-qemu:///system}"
FORCE="${FORCE:-0}"

if ! virsh --connect "$LIBVIRT_URI" dominfo "$VM_NAME" >/dev/null 2>&1; then
  echo "Error: VM '$VM_NAME' does not exist in '$LIBVIRT_URI'." >&2
  exit 1
fi

STATE="$(virsh --connect "$LIBVIRT_URI" domstate "$VM_NAME" 2>/dev/null || echo unknown)"

case "$ACTION" in
  create)
    if virsh --connect "$LIBVIRT_URI" snapshot-info "$VM_NAME" "$SNAPSHOT_NAME" >/dev/null 2>&1; then
      if [[ "$FORCE" != "1" ]]; then
        echo "Error: Snapshot '$SNAPSHOT_NAME' already exists for '$VM_NAME'. Pass FORCE=1 to replace it." >&2
        exit 1
      fi
      virsh --connect "$LIBVIRT_URI" snapshot-delete "$VM_NAME" "$SNAPSHOT_NAME"
    fi
    if [[ "$STATE" == "running" ]]; then
      echo "Note: '$VM_NAME' is running; creating live internal qcow2 snapshot (shutting down first with 'make stop' is cleaner)."
    fi
    virsh --connect "$LIBVIRT_URI" snapshot-create-as "$VM_NAME" \
      --name "$SNAPSHOT_NAME" \
      --description "Clean Win11 dev baseline for winbearable testing"
    echo "Created internal qcow2 snapshot '$SNAPSHOT_NAME'. Note: snapshots are not durable backups."
    ;;
  revert)
    if ! virsh --connect "$LIBVIRT_URI" snapshot-info "$VM_NAME" "$SNAPSHOT_NAME" >/dev/null 2>&1; then
      echo "Error: Snapshot '$SNAPSHOT_NAME' does not exist for '$VM_NAME'." >&2
      exit 1
    fi
    virsh --connect "$LIBVIRT_URI" snapshot-revert "$VM_NAME" --snapshotname "$SNAPSHOT_NAME"
    echo "Reverted '$VM_NAME' to snapshot '$SNAPSHOT_NAME'."
    ;;
  *)
    echo "Error: Unknown action '$ACTION' (expected create|revert)." >&2
    exit 1
    ;;
esac
