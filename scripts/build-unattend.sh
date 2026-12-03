#!/usr/bin/env bash
set -euo pipefail
{ set +x; } 2>/dev/null

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd -- "${SCRIPT_DIR}/.." && pwd)"

UNATTEND_ISO="${UNATTEND_ISO:-${REPO_ROOT}/.local/unattend.iso}"
VM_HOSTNAME="${VM_HOSTNAME:-win11-dev}"
VM_USER="${VM_USER:-${USER:-admin}}"
ENABLE_SSH="${ENABLE_SSH:-1}"
ENABLE_RDP="${ENABLE_RDP:-1}"
ALLOWED_SUBNET="${ALLOWED_SUBNET:-192.168.122.0/24}"
RUN_WINDOWS_UPDATE="${RUN_WINDOWS_UPDATE:-1}"
REBOOT_AFTER_BOOTSTRAP="${REBOOT_AFTER_BOOTSTRAP:-1}"
SSH_PUBKEY="${SSH_PUBKEY:-}"

for cmd in xorriso python3; do
  if ! command -v "$cmd" >/dev/null 2>&1; then
    echo "Error: Required command not found: $cmd" >&2
    exit 1
  fi
done

umask 077
ISO_DIR="$(dirname -- "$UNATTEND_ISO")"
mkdir -p "$ISO_DIR"
STAGING_DIR="$(mktemp -d "${ISO_DIR}/unattend-src.XXXXXX")"
TMP_ISO="${UNATTEND_ISO}.tmp.$$"
chmod 700 "$STAGING_DIR"

cleanup() {
  rm -rf "$STAGING_DIR" "$TMP_ISO"
}
trap cleanup EXIT

cp "${REPO_ROOT}/unattend/autounattend.xml" "${STAGING_DIR}/autounattend.xml"
cp "${REPO_ROOT}/scripts/bootstrap.ps1" "${STAGING_DIR}/bootstrap.ps1"

# Select SSH public key in preference order: explicit SSH_PUBKEY -> ed25519 -> ecdsa -> rsa
KEY_SRC=""
if [[ -n "$SSH_PUBKEY" ]]; then
  if [[ ! -f "$SSH_PUBKEY" ]]; then
    echo "Error: SSH_PUBKEY file not found: $SSH_PUBKEY" >&2
    exit 1
  fi
  KEY_SRC="$SSH_PUBKEY"
else
  for candidate in "${HOME}/.ssh/id_ed25519.pub" "${HOME}/.ssh/id_ecdsa.pub" "${HOME}/.ssh/id_rsa.pub"; do
    if [[ -f "$candidate" ]]; then
      KEY_SRC="$candidate"
      break
    fi
  done
fi

if [[ -n "$KEY_SRC" ]]; then
  cp "$KEY_SRC" "${STAGING_DIR}/authorized_keys"
  echo "[build-unattend] Embedded SSH public key from: $KEY_SRC"
else
  echo "[build-unattend] Warning: No SSH public key found (~/.ssh/id_{ed25519,ecdsa,rsa}.pub); SSH will fall back to password auth unless disabled."
fi

# Non-secret bootstrap configuration consumed by bootstrap.ps1
export VM_USER ENABLE_SSH ENABLE_RDP ALLOWED_SUBNET RUN_WINDOWS_UPDATE REBOOT_AFTER_BOOTSTRAP
python3 - "${STAGING_DIR}/bootstrap-config.json" <<'PYEOF'
import json
import os
import sys

cfg = {
    "vm_user": os.environ.get("VM_USER", "admin"),
    "enable_ssh": os.environ.get("ENABLE_SSH", "1") == "1",
    "enable_rdp": os.environ.get("ENABLE_RDP", "1") == "1",
    "allowed_subnet": os.environ.get("ALLOWED_SUBNET", "192.168.122.0/24"),
    "run_windows_update": os.environ.get("RUN_WINDOWS_UPDATE", "1") == "1",
    "reboot_after_bootstrap": os.environ.get("REBOOT_AFTER_BOOTSTRAP", "1") == "1",
}
with open(sys.argv[1], "w", encoding="utf-8") as fdesc:
    json.dump(cfg, fdesc, indent=2)
PYEOF

VM_HOSTNAME="$VM_HOSTNAME" VM_USER="$VM_USER" ENABLE_RDP="$ENABLE_RDP" ENABLE_SSH="$ENABLE_SSH" \
  "${SCRIPT_DIR}/render-unattend.sh" "${STAGING_DIR}/autounattend.xml"

rm -f "$TMP_ISO"
xorriso -as mkisofs -J -R -V UNATTEND -o "$TMP_ISO" "$STAGING_DIR" >/dev/null 2>&1
chmod 600 "$TMP_ISO"
mv -f "$TMP_ISO" "$UNATTEND_ISO"

echo "[build-unattend] Built credential-bearing unattended ISO: $UNATTEND_ISO (mode 0600)."
echo "[build-unattend] WARNING: $UNATTEND_ISO contains plaintext initial credentials until removed with 'make clean-artifacts'."
