<h1 align="center">🪟 win11-dev-vm</h1>

<p align="center">
  <strong>Automated Windows 11 KVM/libvirt dev VM on Fedora Linux — built for testing <a href="https://github.com/hellqvio86/winbearable">winbearable</a>, WSL2, and Hyper-V tweaks with qcow2 snapshot rollbacks.</strong>
</p>

<p align="center">
  <a href="https://github.com/hellqvio86/win11-dev-vm/actions/workflows/security.yml"><img src="https://github.com/hellqvio86/win11-dev-vm/actions/workflows/security.yml/badge.svg" alt="Security & Validation"></a>
  <img src="https://img.shields.io/badge/Windows_11-x64-0078D6?logo=windows&logoColor=white" alt="Windows 11 x64">
  <img src="https://img.shields.io/badge/QEMU%2FKVM-libvirt_%2B_swtpm-6A5ACD?logo=qemu&logoColor=white" alt="QEMU/KVM + libvirt">
  <img src="https://img.shields.io/badge/Tested-pytest-0A9EDC?logo=pytest&logoColor=white" alt="pytest">
  <img src="https://img.shields.io/badge/Renovate-enabled-1A1F6C?logo=renovatebot&logoColor=white" alt="Renovate">
  <a href="https://opensource.org/licenses/MIT"><img src="https://img.shields.io/badge/License-MIT-yellow.svg" alt="License: MIT"></a>
</p>

---

## ✨ Features

- 🔒 **Windows 11 Hardware Profile:** UEFI + Secure Boot (`OVMF`), virtual **TPM 2.0** (`swtpm`), `q35`, verified on **Fedora Linux 45** (`libvirt` `qemu:///system`).
- 🧠 **Nested Virtualization (`host-passthrough`):** Enables **WSL2** and **Hyper-V firewall** inside the guest VM for [`winbearable`](https://github.com/hellqvio86/winbearable) testing.
- 🔑 **Environment-Variable Secret Injection:** No secrets or license keys are committed to Git. `DEV_PASSWORD` and optional `WIN11_PRODUCT_KEY` are read from environment variables (or a gitignored `.env`) only when building `.local/unattend.iso` (mode `0600`). `VM_USER` (defaults to `$USER`) sets the local Windows Administrator username.
- 🏷️ **Opt-In Host OEM `MSDM` Passthrough (`ENABLE_MSDM=0` default):** Disabled by default. When explicitly enabled (`ENABLE_MSDM=1`), copies `/sys/firmware/acpi/tables/MSDM` to `/var/lib/libvirt/images/msdm-win11-dev.bin` (`0400`, `qemu:qemu`) and passes `--sysinfo host`.
- 🤖 **Observable First-Boot Bootstrap (`C:\bootstrap-status.json`):** Installs VirtIO guest tools (`virtio-win-guest-tools.exe`, `spice-vdagent`, `QEMU-GA`), configures **scoped** SSH/RDP (`ALLOWED_SUBNET=192.168.122.0/24`), enables **WSL2**, installs `uv` + `Git`, and runs **Windows Update** (`PSWindowsUpdate` `2.2.1.5` with `UsoClient` fallback). Wait from the host via `make wait-bootstrap`.
- 🖥️ **High-Res SPICE Display (`virtio` GPU):** Supports dynamic resizing in `virt-manager` (`View → Scale Display → Auto resize VM with window`).
- 📂 **Shared Workspace (`virtiofs`):** Attaches `~/git/winbearable` (`SHARED_DIR`) with tag `winbearable` when present.
- 📸 **Guarded Internal `qcow2` Snapshots:** `make snapshot-clean` / `make revert-clean` require the VM to be stopped unless overridden (`ALLOW_LIVE_SNAPSHOT=1` / `FORCE=1`).
- 🛡️ **Automated Tests & Security Gates:** `pytest` suite (`tests/test_vm_scripts.py`), `ShellCheck`, **TruffleHog**, **Trivy**, and a Windows product-key regex guard.

---

## ⚡ Quickstart

### 1. Install Host Virtualization Packages (One-Time, Fedora)

```bash
make install-host
newgrp libvirt   # or log out and back in
make doctor      # check KVM, nested virt, libvirt, DHCP, OVMF, swtpm, ACLs, disk space
```

*(Uses `dnf` on Fedora; set `EXTERNAL_HOST_INSTALLER=/path/to/script.sh` to opt into a custom host installer script.)*

### 2. Download ISOs

1. Download the official **Windows 11 (multi-edition ISO for x64 devices)** from Microsoft and save it to `.local/Win11.iso` (or pass `WIN11_ISO=/path/to/Win11.iso`).
2. Fetch VirtIO drivers atomically (verifies SHA-256 against upstream `CHECKSUM` when available and writes `.local/virtio-win.iso.meta`):

```bash
make fetch-virtio
```

*(Optional, disabled by default: `make extract-msdm` copies host ACPI `MSDM` to `/var/lib/libvirt/images/msdm-win11-dev.bin` for use with `ENABLE_MSDM=1`.)*

### 3. Set Environment Variables & Create the VM

```bash
export DEV_PASSWORD="your-vm-password"
# export VM_USER="$USER"                                    # defaults to $USER
# export WIN11_PRODUCT_KEY="XXXXX-XXXXX-XXXXX-XXXXX-XXXXX"  # optional
# export ENABLE_SSH=1 ENABLE_RDP=1 ALLOWED_SUBNET="192.168.122.0/24"
# export WIN11_UI_LANG="en-US" WIN11_INPUT_LOCALE="041d:0000041d" WIN11_TIMEZONE="W. Europe Standard Time" WIN11_EDITION="Windows 11 Pro"

make config-summary   # preflight check without creating VM
make create-vm
make gui              # watch Setup in virt-manager
```

> **⚠️ Credential Artifact Notice:** `.local/unattend.iso` contains your initial `DEV_PASSWORD` (and optional `WIN11_PRODUCT_KEY`) in plaintext `autounattend.xml` (`0600`), and AutoLogon is limited to 1 logon. Your initial password remains active in the Windows SAM until you rotate it inside the guest. Once Setup & bootstrap finish, remove the host credential ISO immediately:
> ```bash
> make wait-bootstrap
> make clean-artifacts
> ```

### 4. Snapshot & Test `winbearable`

After `make wait-bootstrap` reports `"state": "completed"` (and after any reboot), shut down cleanly and take your baseline snapshot:

```bash
make stop
make snapshot-clean
make start
```

Connect anytime:

```bash
make rdp   # FreeRDP (prompts interactively for password; pass FREERDP_EXTRA_ARGS=... if needed)
make ssh   # OpenSSH (uses ~/.ssh/id_{ed25519,ecdsa,rsa}.pub when embedded, else password)
```

To mount the `winbearable` `virtiofs` share inside Windows, install [WinFsp](https://winfsp.dev/) in the guest, ensure `VirtioFsSvc` is running (`Start-Service VirtioFsSvc`), and map the `winbearable` tag (e.g. `Z:\winbearable`).

Revert to `clean-base` after testing:

```bash
make stop
make revert-clean
```

---

## 🛠️ Make Targets

| Target | Description |
| :--- | :--- |
| `make test` | Run automated `pytest` suite (`tests/test_vm_scripts.py`) |
| `make doctor` | Run read-only host virtualization, nested virt, DHCP, and ACL diagnostics |
| `make config-summary` | Run preflight and print effective VM configuration (no secrets) |
| `make install-hooks` | Enable `.githooks/pre-commit` |
| `make security-scan` | Run `.githooks/pre-commit` manually |
| `make install-host` | Install Fedora QEMU/KVM, libvirt, `virt-manager`, `swtpm`, OVMF (`sudo`) |
| `make extract-msdm` | Opt-in: copy host ACPI `MSDM` to `/var/lib/libvirt/images/` (`sudo`) |
| `make fetch-virtio` | Atomically download `virtio-win.iso` + write `.meta` provenance |
| `make build-unattend` | Build `.local/unattend.iso` (`0600`) from env vars |
| `make create-vm` | Preflight, validate XML, define, and boot `win11-dev` |
| `make wait-bootstrap` | Poll `C:\bootstrap-status.json` via QEMU-GA until completed/failed |
| `make snapshot-clean` | Create internal `qcow2` snapshot `clean-base` (requires stopped VM or `ALLOW_LIVE_SNAPSHOT=1`) |
| `make revert-clean` | Revert `win11-dev` to `clean-base` (requires stopped VM or `FORCE=1`) |
| `make gui` / `rdp` / `ssh` | Open `virt-manager`, FreeRDP, or OpenSSH |
| `make start` / `stop` / `reboot` / `status` | Manage VM lifecycle and inspect IP |
| `make destroy` | Force power off `win11-dev` (`virsh destroy`, keeps VM and disk) |
| `make clean-artifacts` | Remove `.local/unattend.iso`, generated XML, logs (add `CLEAN_MSDM=1` for MSDM) |
| `make purge` | **Destructive:** undefine VM and delete managed `.qcow2` disk (preserves `.local/*.iso`) |

---

## ⚠️ Limitations & Security Boundaries

- **Plaintext unattended ISO:** `.local/unattend.iso` holds initial credentials until you run `make clean-artifacts`. `.gitignore` only prevents Git commits.
- **SSH without a public key:** If no `~/.ssh/id_{ed25519,ecdsa,rsa}.pub` (or `SSH_PUBKEY`) is found, `bootstrap-status.json` marks SSH as `warn (password-only)` and relies on `ALLOWED_SUBNET` (`192.168.122.0/24`) containment.
- **Internal snapshots are not backups:** `qcow2` internal snapshots live inside the same disk image and are not a substitute for external backups.
- **OEM `MSDM` passthrough:** Disabled by default (`ENABLE_MSDM=0`); Microsoft activation inside a VM is not guaranteed.
- **Windows Update is best-effort:** Failures or `UsoClient` fallbacks are recorded explicitly in `C:\bootstrap-status.json`.
- **Host support:** Tested on **Fedora Linux 45** (`libvirt` `qemu:///system`, `LIBVIRT_IMAGE_DIR=/var/lib/libvirt/images`, `OVMF_DIR=/usr/share/edk2/ovmf`).

---

## 🔧 Troubleshooting

- **`Permission denied` opening `.local/*.iso` under `$HOME`:** Fedora sets `$HOME` to `0700`. `create-vm.sh` applies `setfacl -m u:qemu:--x "$HOME"` and `u:qemu:r` on ISOs (or move ISOs to `/var/lib/libvirt/images`).
- **Inactive `default` libvirt network:** Run `virsh --connect qemu:///system net-start default && virsh --connect qemu:///system net-autostart default`.
- **No guest IP / `make wait-bootstrap` times out:** Ensure `QEMU-GA` is running inside Windows (`Get-Service QEMU-GA`) and `default` has `<dhcp>` enabled (`make doctor`), or pass `VM_IP=<ip>` for `rdp`/`ssh`.
- **OVMF / Secure Boot path missing:** Override `OVMF_DIR=/path/to/ovmf`.
- **Windows Setup sees no disk:** `DISK_BUS=sata` is the deliberate default because Windows 11 WinPE includes native AHCI drivers and avoids `0x80070103` WinPE PnP failures.
- **`C:\bootstrap.lock` left behind after a crash:** Remove `C:\bootstrap.lock` inside the guest before re-running `bootstrap.ps1`.

---

## 📄 License & Third-Party Notices

This project is licensed under the [MIT License](LICENSE).

Windows 11 ISOs and VirtIO driver ISOs are **not** distributed by this repository and remain subject to Microsoft and Red Hat/Fedora licensing terms respectively.

<p align="right">
  <a href="https://www.buymeacoffee.com/olofhellqvc">
    <img src="https://cdn.buymeacoffee.com/buttons/v2/default-yellow.png" alt="Buy Me a Coffee" height="48">
  </a>
</p>
