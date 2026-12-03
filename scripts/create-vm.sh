#!/usr/bin/env bash
set -euo pipefail

VM_NAME="${VM_NAME:-win11-dev}"
VCPUS="${VCPUS:-8}"
RAM_MB="${RAM_MB:-16384}"
DISK_GB="${DISK_GB:-100}"
WIN11_ISO="${WIN11_ISO:-$(pwd)/.local/Win11.iso}"
VIRTIO_ISO="${VIRTIO_ISO:-$(pwd)/.local/virtio-win.iso}"
UNATTEND_ISO="${UNATTEND_ISO:-$(pwd)/.local/unattend.iso}"
MSDM_BIN="${MSDM_BIN:-/var/lib/libvirt/images/msdm-${VM_NAME}.bin}"
SHARED_DIR="${SHARED_DIR:-${HOME}/git/winbearable}"

for req in "$WIN11_ISO" "$VIRTIO_ISO" "$UNATTEND_ISO"; do
  if [[ ! -f "$req" ]]; then
    echo "Error: Required file not found: $req" >&2
    exit 1
  fi
done

if virsh --connect qemu:///system dominfo "$VM_NAME" &>/dev/null; then
  echo "Error: VM '$VM_NAME' already exists. Run 'make purge' first if you want to recreate it." >&2
  exit 1
fi

mkdir -p "$(pwd)/.local"
XML_OUT="$(pwd)/.local/${VM_NAME}.xml"

EXTRA_ARGS=(
  --connect qemu:///system
  --name "$VM_NAME"
  --memory "$RAM_MB"
  --vcpus "$VCPUS"
  --cpu host-passthrough
  --machine q35
  --os-variant win11
  --boot uefi,loader.secure=yes
  --tpm backend.type=emulator,backend.version=2.0,model=tpm-tis
  --disk "size=${DISK_GB},bus=sata,discard=unmap,format=qcow2,boot.order=1"
  --disk "path=${WIN11_ISO},device=cdrom,boot.order=2"
  --disk "path=${VIRTIO_ISO},device=cdrom"
  --disk "path=${UNATTEND_ISO},device=cdrom"
  --network network=default,model=virtio
  --graphics spice
  --video virtio
  --channel unix,target.type=virtio,name=org.qemu.guest_agent.0
  --memorybacking source.type=memfd,access.mode=shared
  --print-xml
)

if [[ -d "$SHARED_DIR" ]]; then
  EXTRA_ARGS+=(--filesystem "source=${SHARED_DIR},target=winbearable,accessmode=passthrough,driver.type=virtiofs")
fi

# Allow qemu user to traverse $HOME (0700 on Fedora) to reach .local/*.iso
if command -v setfacl >/dev/null 2>&1; then
  setfacl -m u:qemu:--x "$HOME" 2>/dev/null || true
fi

if [[ -f "$MSDM_BIN" ]]; then
  EXTRA_ARGS+=(--sysinfo host)
fi

virt-install "${EXTRA_ARGS[@]}" > "$XML_OUT"

# Inject QEMU ACPI MSDM table passthrough if .local/msdm.bin exists
if [[ -f "$MSDM_BIN" ]]; then
  echo "Injecting OEM ACPI MSDM table passthrough from $MSDM_BIN..."
  python3 - "$XML_OUT" "$MSDM_BIN" <<'PYEOF'
import sys
import xml.etree.ElementTree as ET

xml_path, msdm_path = sys.argv[1], sys.argv[2]
QEMU_NS = "http://libvirt.org/schemas/domain/qemu/1.0"
ET.register_namespace("qemu", QEMU_NS)

tree = ET.parse(xml_path)
root = tree.getroot()
# virt-install --print-xml outputs a <domain> or multiple <domain>s (install + post-install); patch the first/all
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

echo "Defining and starting VM '$VM_NAME'..."
virsh --connect qemu:///system define "$XML_OUT"
virsh --connect qemu:///system start "$VM_NAME"
# Automatically press Enter past the 5-second UEFI CD/DVD boot prompt
for _ in 1 2 3 4 5; do
  sleep 1
  virsh --connect qemu:///system send-key "$VM_NAME" KEY_ENTER >/dev/null 2>&1 || true
done
echo "VM '$VM_NAME' started. Open 'virt-manager' or run 'virt-viewer --connect qemu:///system $VM_NAME' to watch installation."
