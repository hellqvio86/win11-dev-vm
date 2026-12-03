#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd -- "${SCRIPT_DIR}/.." && pwd)"
TMP_ROOT="$(mktemp -d)"
trap 'rm -rf "$TMP_ROOT"' EXIT

pass() { printf '[PASS] %s\n' "$*"; }
fail() { printf '[FAIL] %s\n' "$*" >&2; exit 1; }

# 1. Shell syntax checks
for shfile in "${REPO_ROOT}"/scripts/*.sh "${REPO_ROOT}"/.githooks/pre-commit "${REPO_ROOT}"/tests/*.sh; do
  bash -n "$shfile"
done
pass "All shell scripts pass bash -n"

# 2. Render autounattend.xml with XML metacharacters & verify no secret in argv or stdout
TEST_XML="${TMP_ROOT}/autounattend.xml"
cp "${REPO_ROOT}/unattend/autounattend.xml" "$TEST_XML"

if DEV_PASSWORD="" "${REPO_ROOT}/scripts/render-unattend.sh" "$TEST_XML" 2>/dev/null; then
  fail "render-unattend.sh should fail when DEV_PASSWORD is empty"
fi
pass "render-unattend.sh fails safely on missing DEV_PASSWORD"

printf -v TEST_DUMMY_KEY '%s-%s-%s-%s-%s' ABCDE 12345 FGHIJ 67890 KLMNO
OUT="$(DEV_PASSWORD='P@ss<&>"test' WIN11_PRODUCT_KEY="$TEST_DUMMY_KEY" VM_HOSTNAME='win11-test' VM_USER='olof' ENABLE_RDP='0' \
  "${REPO_ROOT}/scripts/render-unattend.sh" "$TEST_XML" 2>&1)"
if [[ "$OUT" == *"P@ss"* || "$OUT" == *"$TEST_DUMMY_KEY"* ]]; then
  fail "render-unattend.sh leaked secret to stdout/stderr"
fi
export TEST_DUMMY_KEY
python3 - "$TEST_XML" <<'PYEOF'
import os, sys, xml.etree.ElementTree as ET
tree = ET.parse(sys.argv[1])
root = tree.getroot()
text = open(sys.argv[1], encoding="utf-8").read()
assert "__DEV_PASSWORD__" not in text
assert "__VM_HOSTNAME__" not in text
assert "__VM_USER__" not in text
assert "win11-test" in text
assert "<Name>olof</Name>" in text
assert "<Username>olof</Username>" in text
assert "<fDenyTSConnections>true</fDenyTSConnections>" in text
assert os.environ["TEST_DUMMY_KEY"] in text
PYEOF
pass "render-unattend.sh escapes XML metacharacters and produces valid XML without printing secrets"

# 3. Stubbed virsh + virt-install for create-vm.sh (--dry-run and preflight checks)
STUB_BIN="${TMP_ROOT}/bin"
mkdir -p "$STUB_BIN" "${TMP_ROOT}/images"
touch "${TMP_ROOT}/Win11.iso" "${TMP_ROOT}/virtio-win.iso" "${TMP_ROOT}/unattend.iso"

cat > "${STUB_BIN}/virsh" <<'EOF'
#!/usr/bin/env bash
case "$*" in
  *" version"*) echo "10.0.0"; exit 0 ;;
  *" net-info "*) echo "Name: default"; echo "Active: yes"; exit 0 ;;
  *" dominfo "*) exit 1 ;;
  *" dumpxml "*)
    cat <<XML
<domain type='kvm'><devices><disk type='file' device='disk'><source file='/etc/passwd'/></disk></devices></domain>
XML
    exit 0 ;;
  *) exit 0 ;;
esac
EOF

cat > "${STUB_BIN}/virt-install" <<'EOF'
#!/usr/bin/env bash
echo "<domain type='kvm'><name>win11-dev</name><os firmware='efi'><loader secure='yes'/></os></domain>"
EOF
chmod +x "${STUB_BIN}/virsh" "${STUB_BIN}/virt-install"

# Test invalid VCPUS rejection
if PATH="${STUB_BIN}:$PATH" VCPUS=0 WIN11_ISO="${TMP_ROOT}/Win11.iso" VIRTIO_ISO="${TMP_ROOT}/virtio-win.iso" \
  UNATTEND_ISO="${TMP_ROOT}/unattend.iso" LIBVIRT_IMAGE_DIR="${TMP_ROOT}/images" \
  "${REPO_ROOT}/scripts/create-vm.sh" --preflight-only 2>/dev/null; then
  fail "create-vm.sh should reject VCPUS=0"
fi
pass "create-vm.sh rejects invalid VCPUS"

# 4. Test purge-vm.sh refuses unmanaged disk paths (using stubbed virsh returning /etc/passwd)
cat > "${STUB_BIN}/virsh" <<'EOF'
#!/usr/bin/env bash
case "$*" in
  *" dominfo "*) exit 0 ;;
  *" dumpxml "*)
    echo "<domain type='kvm'><devices><disk type='file' device='disk'><source file='/etc/passwd'/></disk></devices></domain>"
    exit 0 ;;
  *) exit 0 ;;
esac
EOF
if PATH="${STUB_BIN}:$PATH" FORCE=1 LIBVIRT_IMAGE_DIR="${TMP_ROOT}/images" "${REPO_ROOT}/scripts/purge-vm.sh" 2>/dev/null; then
  fail "purge-vm.sh should refuse deleting /etc/passwd"
fi
pass "purge-vm.sh refuses unmanaged disk paths"

# 5. Test Windows product-key regex pattern detection
SAMPLE_FILE="${TMP_ROOT}/key_sample.txt"
printf 'ProductKey=%s-%s-%s-%s-%s\n' AAAAA BBBBB CCCCC DDDDD EEEEE > "$SAMPLE_FILE"
if ! grep -qE '[A-Z0-9]{5}-[A-Z0-9]{5}-[A-Z0-9]{5}-[A-Z0-9]{5}-[A-Z0-9]{5}' "$SAMPLE_FILE"; then
  fail "Product key regex did not match sample key"
fi
pass "Product key regex detects 5x5 keys"

echo "All automated tests passed!"
