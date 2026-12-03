import base64
import json
import os
import re
import stat
import subprocess
import xml.etree.ElementTree as ET
from pathlib import Path

import pytest

REPO_ROOT = Path(__file__).resolve().parent.parent


def _write_executable(path: Path, content: str) -> None:
    path.write_text(content, encoding="utf-8")
    path.chmod(0o755)


def test_shell_scripts_syntax() -> None:
    scripts = sorted((REPO_ROOT / "scripts").glob("*.sh")) + [REPO_ROOT / ".githooks" / "pre-commit"]
    for script in scripts:
        res = subprocess.run(["bash", "-n", str(script)], capture_output=True, text=True)
        assert res.returncode == 0, f"bash -n failed for {script}: {res.stderr}"


def test_render_unattend_requires_password(tmp_path: Path) -> None:
    xml_copy = tmp_path / "autounattend.xml"
    xml_copy.write_text((REPO_ROOT / "unattend" / "autounattend.xml").read_text(encoding="utf-8"), encoding="utf-8")
    env = os.environ.copy()
    env["DEV_PASSWORD"] = ""
    res = subprocess.run(
        [str(REPO_ROOT / "scripts" / "render-unattend.sh"), str(xml_copy)],
        env=env,
        capture_output=True,
        text=True,
    )
    assert res.returncode != 0


def test_render_unattend_xml_escaping_and_custom_params(tmp_path: Path) -> None:
    xml_copy = tmp_path / "autounattend.xml"
    xml_copy.write_text((REPO_ROOT / "unattend" / "autounattend.xml").read_text(encoding="utf-8"), encoding="utf-8")
    dummy_key = "-".join(["ABCDE", "12345", "FGHIJ", "67890", "KLMNO"])
    secret_pw = 'P@ss<&>"test'

    env = os.environ.copy()
    env.update(
        {
            "DEV_PASSWORD": secret_pw,
            "WIN11_PRODUCT_KEY": dummy_key,
            "VM_HOSTNAME": "win11-test",
            "VM_USER": "olof",
            "WIN11_UI_LANG": "en-GB",
            "WIN11_INPUT_LOCALE": "0809:00000809",
            "WIN11_TIMEZONE": "GMT Standard Time",
            "WIN11_EDITION": "Windows 11 Enterprise",
            "ENABLE_RDP": "0",
        }
    )
    res = subprocess.run(
        [str(REPO_ROOT / "scripts" / "render-unattend.sh"), str(xml_copy)],
        env=env,
        capture_output=True,
        text=True,
    )
    assert res.returncode == 0, res.stderr
    combined_out = res.stdout + res.stderr
    assert "P@ss" not in combined_out
    assert dummy_key not in combined_out

    rendered = xml_copy.read_text(encoding="utf-8")
    ET.fromstring(rendered)
    for placeholder in (
        "__DEV_PASSWORD__",
        "__VM_HOSTNAME__",
        "__VM_USER__",
        "__WIN11_UI_LANG__",
        "__WIN11_INPUT_LOCALE__",
        "__WIN11_TIMEZONE__",
        "__WIN11_EDITION__",
    ):
        assert placeholder not in rendered
    assert "win11-test" in rendered
    assert "<Name>olof</Name>" in rendered
    assert "<Username>olof</Username>" in rendered
    assert "<fDenyTSConnections>true</fDenyTSConnections>" in rendered
    assert dummy_key in rendered
    assert "Windows 11 Enterprise" in rendered


def test_render_unattend_rejects_invalid_edition(tmp_path: Path) -> None:
    xml_copy = tmp_path / "autounattend.xml"
    xml_copy.write_text((REPO_ROOT / "unattend" / "autounattend.xml").read_text(encoding="utf-8"), encoding="utf-8")
    env = os.environ.copy()
    env.update({"DEV_PASSWORD": "pw", "WIN11_EDITION": "Windows 95"})
    res = subprocess.run(
        [str(REPO_ROOT / "scripts" / "render-unattend.sh"), str(xml_copy)],
        env=env,
        capture_output=True,
        text=True,
    )
    assert res.returncode != 0


def test_build_unattend_0600_and_cleanup_on_failure(tmp_path: Path) -> None:
    stub_bin = tmp_path / "bin"
    stub_bin.mkdir()
    _write_executable(
        stub_bin / "xorriso",
        """#!/usr/bin/env bash
for arg in "$@"; do
  if [[ "$prev" == "-o" ]]; then
    echo "iso" > "$arg"
  fi
  prev="$arg"
done
exit 0
""",
    )
    out_iso = tmp_path / "unattend.iso"
    env = os.environ.copy()
    env.update(
        {
            "PATH": f"{stub_bin}:{env['PATH']}",
            "UNATTEND_ISO": str(out_iso),
            "DEV_PASSWORD": "pw",
            "VM_USER": "olof",
        }
    )
    res = subprocess.run([str(REPO_ROOT / "scripts" / "build-unattend.sh")], env=env, capture_output=True, text=True)
    assert res.returncode == 0, res.stderr
    assert out_iso.exists()
    assert stat.S_IMODE(out_iso.stat().st_mode) == 0o600
    assert not list(tmp_path.glob("unattend-src.*"))

    # Simulated failure removes temp staging & tmp iso
    _write_executable(stub_bin / "xorriso", "#!/usr/bin/env bash\nexit 2\n")
    out_iso2 = tmp_path / "unattend_fail.iso"
    env["UNATTEND_ISO"] = str(out_iso2)
    res_fail = subprocess.run([str(REPO_ROOT / "scripts" / "build-unattend.sh")], env=env, capture_output=True, text=True)
    assert res_fail.returncode != 0
    assert not out_iso2.exists()
    assert not list(tmp_path.glob("unattend-src.*"))


def test_create_vm_preflight_and_dry_run_xml_contract(tmp_path: Path) -> None:
    stub_bin = tmp_path / "bin"
    stub_bin.mkdir()
    img_dir = tmp_path / "images"
    ovmf_dir = tmp_path / "ovmf"
    shared_dir = tmp_path / "winbearable"
    img_dir.mkdir()
    ovmf_dir.mkdir()
    shared_dir.mkdir()

    for name in ("Win11.iso", "virtio-win.iso", "unattend.iso"):
        (tmp_path / name).write_text("iso", encoding="utf-8")
    msdm = tmp_path / "msdm.bin"
    msdm.write_bytes(b"MSDM")
    kvm_dev = tmp_path / "kvm"
    kvm_dev.write_text("", encoding="utf-8")

    _write_executable(
        stub_bin / "df",
        """#!/usr/bin/env bash
echo "Avail"
echo "500G"
""",
    )
    _write_executable(
        stub_bin / "virsh",
        """#!/usr/bin/env bash
case "$*" in
  *" version"*) echo "10.0.0"; exit 0 ;;
  *" net-info "*) echo "Name: default"; echo "Active: yes"; exit 0 ;;
  *" dominfo "*) exit 1 ;;
  *) exit 0 ;;
esac
""",
    )
    _write_executable(
        stub_bin / "virt-install",
        """#!/usr/bin/env bash
fs_xml=""
for a in "$@"; do
  if [[ "$a" == *"virtiofs"* ]]; then
    fs_xml="<filesystem type='mount'><target dir='winbearable'/></filesystem>"
  fi
done
cat <<XML
<domain type='kvm'>
  <name>win11-dev</name>
  <os firmware='efi'><type machine='pc-q35-9.0'>hvm</type><loader secure='yes'/></os>
  <cpu mode='host-passthrough'/>
  <devices>
    <disk type='file' device='disk'><source file='/var/lib/libvirt/images/win11-dev.qcow2'/></disk>
    <disk type='file' device='cdrom'><source file='Win11.iso'/></disk>
    <disk type='file' device='cdrom'><source file='virtio-win.iso'/></disk>
    <disk type='file' device='cdrom'><source file='unattend.iso'/></disk>
    <tpm model='tpm-tis'><backend type='emulator' version='2.0'/></tpm>
    ${fs_xml}
  </devices>
</domain>
XML
""",
    )

    base_env = os.environ.copy()
    base_env.update(
        {
            "PATH": f"{stub_bin}:{base_env['PATH']}",
            "WIN11_ISO": str(tmp_path / "Win11.iso"),
            "VIRTIO_ISO": str(tmp_path / "virtio-win.iso"),
            "UNATTEND_ISO": str(tmp_path / "unattend.iso"),
            "LIBVIRT_IMAGE_DIR": str(img_dir),
            "OVMF_DIR": str(ovmf_dir),
            "KVM_DEVICE": str(kvm_dev),
            "SHARED_DIR": str(shared_dir),
            "ENABLE_MSDM": "1",
            "MSDM_BIN": str(msdm),
        }
    )

    # Invalid VCPUS rejected
    bad_env = base_env.copy()
    bad_env["VCPUS"] = "0"
    bad_res = subprocess.run(
        [str(REPO_ROOT / "scripts" / "create-vm.sh"), "--preflight-only"],
        env=bad_env,
        capture_output=True,
        text=True,
    )
    assert bad_res.returncode != 0

    # Dry-run succeeds and validates XML contract including MSDM + virtiofs
    res = subprocess.run(
        [str(REPO_ROOT / "scripts" / "create-vm.sh"), "--dry-run"],
        env=base_env,
        capture_output=True,
        text=True,
    )
    assert res.returncode == 0, res.stderr
    xml_out = (REPO_ROOT / ".local" / "win11-dev.xml").read_text(encoding="utf-8")
    assert "-acpitable" in xml_out
    assert "winbearable" in xml_out


def test_purge_vm_refuses_unmanaged_and_deletes_managed_qcow2(tmp_path: Path) -> None:
    stub_bin = tmp_path / "bin"
    stub_bin.mkdir()
    img_dir = tmp_path / "images"
    img_dir.mkdir()
    managed_qcow2 = img_dir / "win11-dev.qcow2"
    managed_qcow2.write_text("disk", encoding="utf-8")
    iso_file = tmp_path / "Win11.iso"
    iso_file.write_text("iso", encoding="utf-8")

    # Case 1: unmanaged path -> refused
    _write_executable(
        stub_bin / "virsh",
        """#!/usr/bin/env bash
case "$*" in
  *" dominfo "*) exit 0 ;;
  *" dumpxml "*) echo "<domain><devices><disk type='file' device='disk'><source file='/etc/passwd'/></disk></devices></domain>"; exit 0 ;;
  *) exit 0 ;;
esac
""",
    )
    env = os.environ.copy()
    env.update({"PATH": f"{stub_bin}:{env['PATH']}", "FORCE": "1", "LIBVIRT_IMAGE_DIR": str(img_dir)})
    res_bad = subprocess.run([str(REPO_ROOT / "scripts" / "purge-vm.sh")], env=env, capture_output=True, text=True)
    assert res_bad.returncode != 0

    # Case 2: managed path -> deleted, ISO preserved
    _write_executable(
        stub_bin / "virsh",
        f"""#!/usr/bin/env bash
case "$*" in
  *" dominfo "*) exit 0 ;;
  *" domstate "*) echo "shut off"; exit 0 ;;
  *" dumpxml "*) echo "<domain><devices><disk type='file' device='disk'><source file='{managed_qcow2}'/></disk><disk type='file' device='cdrom'><source file='{iso_file}'/></disk></devices></domain>"; exit 0 ;;
  *) exit 0 ;;
esac
""",
    )
    res_ok = subprocess.run([str(REPO_ROOT / "scripts" / "purge-vm.sh")], env=env, capture_output=True, text=True)
    assert res_ok.returncode == 0, res_ok.stderr
    assert not managed_qcow2.exists()
    assert iso_file.exists()


def test_snapshot_vm_guards_live_operations(tmp_path: Path) -> None:
    stub_bin = tmp_path / "bin"
    stub_bin.mkdir()
    _write_executable(
        stub_bin / "virsh",
        """#!/usr/bin/env bash
case "$*" in
  *" dominfo "*) exit 0 ;;
  *" domstate "*) echo "running"; exit 0 ;;
  *" snapshot-info "*) exit 0 ;;
  *) exit 0 ;;
esac
""",
    )
    env = os.environ.copy()
    env["PATH"] = f"{stub_bin}:{env['PATH']}"

    res_create = subprocess.run(
        [str(REPO_ROOT / "scripts" / "snapshot-vm.sh"), "create", "clean-base"],
        env=env,
        capture_output=True,
        text=True,
    )
    assert res_create.returncode != 0

    res_revert = subprocess.run(
        [str(REPO_ROOT / "scripts" / "snapshot-vm.sh"), "revert", "clean-base"],
        env=env,
        capture_output=True,
        text=True,
    )
    assert res_revert.returncode != 0


def test_wait_bootstrap_stubbed_completion_and_failure(tmp_path: Path) -> None:
    stub_bin = tmp_path / "bin"
    stub_bin.mkdir()
    payload_ok = base64.b64encode(json.dumps({"state": "completed", "needs_reboot": False}).encode()).decode()
    _write_executable(
        stub_bin / "virsh",
        f"""#!/usr/bin/env bash
case "$*" in
  *"dominfo"*) exit 0 ;;
  *"domstate"*) echo "running"; exit 0 ;;
  *"guest-file-open"*) echo '{{"return": 1}}'; exit 0 ;;
  *"guest-file-read"*) echo '{{"return": {{"buf-b64": "{payload_ok}"}}}}'; exit 0 ;;
  *"guest-file-close"*) echo '{{"return": {{}}}}'; exit 0 ;;
  *) exit 0 ;;
esac
""",
    )
    env = os.environ.copy()
    env.update({"PATH": f"{stub_bin}:{env['PATH']}", "BOOTSTRAP_WAIT_SECONDS": "5", "POLL_INTERVAL": "1"})
    res_ok = subprocess.run([str(REPO_ROOT / "scripts" / "wait-bootstrap.sh")], env=env, capture_output=True, text=True)
    assert res_ok.returncode == 0, res_ok.stderr

    payload_fail = base64.b64encode(json.dumps({"state": "failed", "error": "boom"}).encode()).decode()
    _write_executable(
        stub_bin / "virsh",
        f"""#!/usr/bin/env bash
case "$*" in
  *"dominfo"*) exit 0 ;;
  *"domstate"*) echo "running"; exit 0 ;;
  *"guest-file-open"*) echo '{{"return": 1}}'; exit 0 ;;
  *"guest-file-read"*) echo '{{"return": {{"buf-b64": "{payload_fail}"}}}}'; exit 0 ;;
  *"guest-file-close"*) echo '{{"return": {{}}}}'; exit 0 ;;
  *) exit 0 ;;
esac
""",
    )
    res_fail = subprocess.run([str(REPO_ROOT / "scripts" / "wait-bootstrap.sh")], env=env, capture_output=True, text=True)
    assert res_fail.returncode != 0
    assert "boom" in res_fail.stderr


def test_product_key_regex_detects_5x5_keys() -> None:
    pattern = re.compile(r"[A-Z0-9]{5}-[A-Z0-9]{5}-[A-Z0-9]{5}-[A-Z0-9]{5}-[A-Z0-9]{5}")
    sample = "-".join(["AAAAA", "BBBBB", "CCCCC", "DDDDD", "EEEEE"])
    assert pattern.search(f"ProductKey={sample}")
