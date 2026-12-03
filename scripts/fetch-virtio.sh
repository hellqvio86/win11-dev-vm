#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd -- "${SCRIPT_DIR}/.." && pwd)"

VIRTIO_ISO="${VIRTIO_ISO:-${REPO_ROOT}/.local/virtio-win.iso}"
VIRTIO_URL="${VIRTIO_URL:-https://fedorapeople.org/groups/virt/virtio-win/direct-downloads/stable-virtio/virtio-win.iso}"
VIRTIO_CHECKSUMS_URL="${VIRTIO_CHECKSUMS_URL:-https://fedorapeople.org/groups/virt/virtio-win/direct-downloads/stable-virtio/CHECKSUM}"

mkdir -p "$(dirname -- "$VIRTIO_ISO")"
TMP_ISO="${VIRTIO_ISO}.tmp.$$"
TMP_SUM="${VIRTIO_ISO}.sum.$$"

cleanup() {
  rm -f "$TMP_ISO" "$TMP_SUM"
}
trap cleanup EXIT

echo "Downloading VirtIO drivers ISO from $VIRTIO_URL..."
curl -fL --proto '=https' --tlsv1.2 -o "$TMP_ISO" "$VIRTIO_URL"

ACTUAL_SHA256="$(sha256sum "$TMP_ISO" | awk '{print $1}')"
VERIFIED="unverified (no upstream checksum matched)"
if curl -fsSL --proto '=https' --tlsv1.2 -o "$TMP_SUM" "$VIRTIO_CHECKSUMS_URL" 2>/dev/null; then
  EXPECTED_SHA256="$(awk '/SHA256.*virtio-win\.iso/ {print $NF} /^[a-fA-F0-9]{64}[[:space:]]+\*?virtio-win\.iso/ {print $1}' "$TMP_SUM" | head -n 1 || true)"
  if [[ -n "$EXPECTED_SHA256" ]]; then
    if [[ "${ACTUAL_SHA256,,}" != "${EXPECTED_SHA256,,}" ]]; then
      echo "Error: SHA-256 mismatch for downloaded virtio-win.iso (expected $EXPECTED_SHA256, got $ACTUAL_SHA256)." >&2
      exit 1
    fi
    VERIFIED="verified (SHA-256 matched upstream CHECKSUM)"
  fi
fi

mv -f "$TMP_ISO" "$VIRTIO_ISO"
cat > "${VIRTIO_ISO}.meta" <<EOF
url=${VIRTIO_URL}
downloaded_utc=$(date -u +%Y-%m-%dT%H:%M:%SZ)
sha256=${ACTUAL_SHA256}
verification=${VERIFIED}
EOF

echo "Saved $VIRTIO_ISO ($VERIFIED, sha256: $ACTUAL_SHA256)."
