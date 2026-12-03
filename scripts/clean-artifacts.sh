#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd -- "${SCRIPT_DIR}/.." && pwd)"

VM_NAME="${VM_NAME:-win11-dev}"
UNATTEND_ISO="${UNATTEND_ISO:-${REPO_ROOT}/.local/unattend.iso}"
MSDM_BIN="${MSDM_BIN:-/var/lib/libvirt/images/msdm-${VM_NAME}.bin}"
CLEAN_MSDM="${CLEAN_MSDM:-0}"
FORCE="${FORCE:-0}"

TARGETS=("$UNATTEND_ISO" "${REPO_ROOT}/.local/${VM_NAME}.xml")
shopt -s nullglob
for d in "${REPO_ROOT}"/.local/unattend-src* "${REPO_ROOT}"/.local/*.log; do
  TARGETS+=("$d")
done
shopt -u nullglob

echo "Artifacts queued for removal (downloaded Win11.iso and virtio-win.iso are preserved):"
found=0
for t in "${TARGETS[@]}"; do
  if [[ -e "$t" ]]; then
    echo "  - $t"
    found=1
  fi
done
if [[ "$CLEAN_MSDM" == "1" && -e "$MSDM_BIN" ]]; then
  echo "  - $MSDM_BIN (requires sudo; note: deleting local copy does not revoke copies already injected into a VM)"
  found=1
fi

if (( !found )); then
  echo "  (none found)"
  exit 0
fi

if [[ "$FORCE" != "1" ]]; then
  read -r -p "Remove these generated artifacts? [y/N] " reply
  case "$reply" in
    [yY]|[yY][eE][sS]) ;;
    *) echo "Aborted."; exit 1 ;;
  esac
fi

for t in "${TARGETS[@]}"; do
  if [[ -e "$t" ]]; then
    rm -rf -- "$t"
  fi
done

if [[ "$CLEAN_MSDM" == "1" && -e "$MSDM_BIN" ]]; then
  sudo rm -f -- "$MSDM_BIN"
fi

echo "Cleaned generated artifacts."
