#!/usr/bin/env bash
set -euo pipefail

MODE="${1:?Usage: vm-connect.sh <rdp|ssh|ip>}"
VM_NAME="${VM_NAME:-win11-dev}"
LIBVIRT_URI="${LIBVIRT_URI:-qemu:///system}"
VM_USER="${VM_USER:-${USER:-admin}}"
IP_WAIT_SECONDS="${IP_WAIT_SECONDS:-30}"
FREERDP_EXTRA_ARGS="${FREERDP_EXTRA_ARGS:-}"

resolve_ip() {
  if [[ -n "${VM_IP:-}" ]]; then
    echo "$VM_IP"
    return 0
  fi

  if ! virsh --connect "$LIBVIRT_URI" dominfo "$VM_NAME" >/dev/null 2>&1; then
    echo "Error: VM '$VM_NAME' does not exist." >&2
    return 1
  fi

  local state
  state="$(virsh --connect "$LIBVIRT_URI" domstate "$VM_NAME" 2>/dev/null || echo unknown)"
  if [[ "$state" != "running" ]]; then
    echo "Error: VM '$VM_NAME' is not running (state: $state). Start it with 'make start'." >&2
    return 1
  fi

  local deadline=$((SECONDS + IP_WAIT_SECONDS))
  local ip=""
  while (( SECONDS <= deadline )); do
    ip="$(virsh --connect "$LIBVIRT_URI" domifaddr "$VM_NAME" 2>/dev/null | awk '/ipv4/ {sub(/\/.*/, "", $4); print $4; exit}' || true)"
    if [[ -z "$ip" ]]; then
      ip="$(virsh --connect "$LIBVIRT_URI" domifaddr "$VM_NAME" --source lease 2>/dev/null | awk '/ipv4/ {sub(/\/.*/, "", $4); print $4; exit}' || true)"
    fi
    if [[ -n "$ip" ]]; then
      echo "$ip"
      return 0
    fi
    sleep 2
  done

  echo "Error: Timed out after ${IP_WAIT_SECONDS}s waiting for an IPv4 address on '$VM_NAME' (check QEMU Guest Agent / DHCP lease, or pass VM_IP=...)." >&2
  return 1
}

TARGET_IP="$(resolve_ip)"

case "$MODE" in
  ip)
    echo "$TARGET_IP"
    ;;
  ssh)
    command -v ssh >/dev/null 2>&1 || { echo "Error: ssh client not found." >&2; exit 1; }
    exec ssh "${VM_USER}@${TARGET_IP}"
    ;;
  rdp)
    # Word-split optional extra flags intentionally when provided by operator; never pass passwords on argv.
    read -r -a extra_args <<<"$FREERDP_EXTRA_ARGS"
    if command -v xfreerdp3 >/dev/null 2>&1; then
      exec xfreerdp3 "/v:${TARGET_IP}" "/u:${VM_USER}" /dynamic-resolution /clipboard "${extra_args[@]}"
    elif command -v xfreerdp >/dev/null 2>&1; then
      exec xfreerdp "/v:${TARGET_IP}" "/u:${VM_USER}" /dynamic-resolution /clipboard "${extra_args[@]}"
    else
      echo "Error: Neither xfreerdp3 nor xfreerdp is installed (run 'make install-host')." >&2
      exit 1
    fi
    ;;
  *)
    echo "Error: Unknown mode '$MODE' (expected rdp|ssh|ip)." >&2
    exit 1
    ;;
esac
