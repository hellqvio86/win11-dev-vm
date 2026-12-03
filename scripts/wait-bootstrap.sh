#!/usr/bin/env bash
set -euo pipefail

VM_NAME="${VM_NAME:-win11-dev}"
LIBVIRT_URI="${LIBVIRT_URI:-qemu:///system}"
BOOTSTRAP_WAIT_SECONDS="${BOOTSTRAP_WAIT_SECONDS:-900}"
POLL_INTERVAL="${POLL_INTERVAL:-10}"
STATUS_FILE="${STATUS_FILE:-C:\\bootstrap-status.json}"

log_phase() {
  printf '[%s] [wait-bootstrap] %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$*"
}

if ! command -v virsh >/dev/null 2>&1 || ! command -v python3 >/dev/null 2>&1; then
  echo "Error: virsh and python3 are required." >&2
  exit 1
fi

read_guest_status() {
  local open_json handle read_json b64
  open_json="$(virsh --connect "$LIBVIRT_URI" qemu-agent-command "$VM_NAME" \
    "{\"execute\":\"guest-file-open\",\"arguments\":{\"path\":\"${STATUS_FILE//\\/\\\\}\",\"mode\":\"r\"}}" 2>/dev/null || true)"
  if [[ -z "$open_json" ]]; then
    return 1
  fi
  handle="$(python3 -c 'import json,sys; print(json.load(sys.stdin)["return"])' <<<"$open_json" 2>/dev/null || true)"
  if [[ -z "$handle" ]]; then
    return 1
  fi
  read_json="$(virsh --connect "$LIBVIRT_URI" qemu-agent-command "$VM_NAME" \
    "{\"execute\":\"guest-file-read\",\"arguments\":{\"handle\":${handle},\"count\":65536}}" 2>/dev/null || true)"
  virsh --connect "$LIBVIRT_URI" qemu-agent-command "$VM_NAME" \
    "{\"execute\":\"guest-file-close\",\"arguments\":{\"handle\":${handle}}}" >/dev/null 2>&1 || true
  b64="$(python3 -c 'import json,sys; print(json.load(sys.stdin)["return"]["buf-b64"])' <<<"$read_json" 2>/dev/null || true)"
  if [[ -z "$b64" ]]; then
    return 1
  fi
  python3 -c 'import base64,sys; print(base64.b64decode(sys.argv[1]).decode("utf-8-sig"))' "$b64"
}

deadline=$((SECONDS + BOOTSTRAP_WAIT_SECONDS))
saw_agent=0
waited_reboot=0

log_phase "Waiting for $VM_NAME bootstrap status ($STATUS_FILE, timeout: ${BOOTSTRAP_WAIT_SECONDS}s)..."

while (( SECONDS <= deadline )); do
  if ! virsh --connect "$LIBVIRT_URI" dominfo "$VM_NAME" >/dev/null 2>&1; then
    echo "Error: VM '$VM_NAME' is not defined." >&2
    exit 1
  fi

  state="$(virsh --connect "$LIBVIRT_URI" domstate "$VM_NAME" 2>/dev/null || echo unknown)"
  if [[ "$state" != "running" ]]; then
    log_phase "VM '$VM_NAME' state is '$state'; waiting..."
    sleep "$POLL_INTERVAL"
    continue
  fi

  if status_json="$(read_guest_status)"; then
    saw_agent=1
    parsed="$(python3 -c '
import json, sys
d = json.loads(sys.stdin.read())
print(d.get("state", "unknown"))
print("1" if d.get("needs_reboot") else "0")
print(d.get("error") or "")
' <<<"$status_json" 2>/dev/null || true)"
    b_state="$(sed -n '1p' <<<"$parsed")"
    needs_reboot="$(sed -n '2p' <<<"$parsed")"
    b_error="$(sed -n '3p' <<<"$parsed")"

    if [[ "$b_state" == "failed" ]]; then
      echo "Error: Guest bootstrap failed: ${b_error:-see C:\\bootstrap.log}" >&2
      exit 1
    elif [[ "$b_state" == "completed" ]]; then
      if [[ "$needs_reboot" == "1" && "$waited_reboot" == "0" ]]; then
        log_phase "Bootstrap completed with needs_reboot=true; waiting for post-reboot QEMU-GA readiness..."
        waited_reboot=1
        sleep 15
        continue
      fi
      log_phase "Bootstrap completed cleanly (needs_reboot=$needs_reboot)."
      echo "$status_json"
      exit 0
    else
      log_phase "Bootstrap state: ${b_state:-unknown}..."
    fi
  else
    log_phase "Waiting for QEMU Guest Agent and $STATUS_FILE..."
  fi

  sleep "$POLL_INTERVAL"
done

if (( !saw_agent )); then
  echo "Error: Timed out after ${BOOTSTRAP_WAIT_SECONDS}s and QEMU Guest Agent never responded (VirtIO guest tools may still be installing or failed)." >&2
else
  echo "Error: Timed out after ${BOOTSTRAP_WAIT_SECONDS}s waiting for terminal bootstrap status." >&2
fi
exit 1
