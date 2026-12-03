<h1 align="center">🪟 win11-dev-vm</h1>

<p align="center">
  <strong>Automated Windows 11 Pro KVM/libvirt dev VM on Fedora Linux — built for testing <a href="https://github.com/hellqvio86/winbearable">winbearable</a>, WSL2, and Hyper-V tweaks with instant snapshot rollbacks.</strong>
</p>

<p align="center">
  <a href="https://github.com/hellqvio86/win11-dev-vm/actions/workflows/security.yml"><img src="https://github.com/hellqvio86/win11-dev-vm/actions/workflows/security.yml/badge.svg" alt="Security Scan"></a>
  <img src="https://img.shields.io/badge/Windows_11-Pro_x64-0078D6?logo=windows&logoColor=white" alt="Windows 11 Pro x64">
  <img src="https://img.shields.io/badge/QEMU%2FKVM-libvirt_%2B_swtpm-6A5ACD?logo=qemu&logoColor=white" alt="QEMU/KVM + libvirt">
  <img src="https://img.shields.io/badge/Renovate-enabled-1A1F6C?logo=renovatebot&logoColor=white" alt="Renovate">
  <a href="https://opensource.org/licenses/MIT"><img src="https://img.shields.io/badge/License-MIT-yellow.svg" alt="License: MIT"></a>
</p>

---

## ✨ Features

- 🔒 **Full Windows 11 Compliance:** UEFI + Secure Boot (`OVMF`) + virtual **TPM 2.0** (`swtpm`).
- 🧠 **Nested Virtualization (`host-passthrough`):** Run **WSL2** and **Hyper-V firewall** inside the guest VM to test [`winbearable`](https://github.com/hellqvio86/winbearable) end-to-end.
- 🔑 **Environment Variable Secret Injection:** Zero secrets or license keys in Git — the optional Windows 11 product key (`WIN11_PRODUCT_KEY`) and local `dev` password (`DEV_PASSWORD`) are read from environment variables (or a gitignored `.env` file) only when building `.local/unattend.iso`.
- 🏷️ **Optional Host OEM `MSDM` Passthrough:** Installs `/sys/firmware/acpi/tables/MSDM` to `/var/lib/libvirt/images/msdm-win11-dev.bin` (`0400`, `qemu:qemu`) and passes host SMBIOS (`--sysinfo host`). *(Digital entitlement / OEM activation inside a VM is not guaranteed by Microsoft, but Windows 11 Pro runs cleanly for dev/testing.)*
- 🤖 **Unattended Install & Bootstrap:** Installs VirtIO guest tools (`virtio-win-guest-tools.exe`, `spice-vdagent`, `QEMU Guest Agent`), enables **RDP**, **OpenSSH Server**, and **WSL2**, installs `uv` + `Git`, runs **Windows Update** (`PSWindowsUpdate`), and reboots automatically.
- 🖥️ **High-Res SPICE Display (`virtio` GPU):** Supports dynamic window resizing in `virt-manager` (`View → Scale Display → Auto resize VM with window`) and resolutions up to 4K.
- 📂 **Shared Workspace (`virtiofs`):** Mounts `~/git/winbearable` (`SHARED_DIR`) directly into the VM.
- 📸 **Instant Snapshot Rollbacks:** `make snapshot-clean` and `make revert-clean` reset Windows in seconds after destructive tests.
- 🛡️ **Built-In Security Gates:** `.githooks/pre-commit` + GitHub Actions run **TruffleHog**, **Trivy**, and a Windows product-key regex guard.

---

## ⚡ Quickstart

### 1. Install Host Virtualization Packages (One-Time)

```bash
make install-host
newgrp libvirt   # or log out and back in
```

*(Installs `@virtualization`, `virt-manager`, `virt-viewer`, `edk2-ovmf`, `swtpm`, `virtiofsd`, `xorriso`, `freerdp`, enables `libvirtd`, and adds your user to `libvirt,kvm`.)*

### 2. Download ISOs & Prepare OEM `MSDM`

1. Download the official **Windows 11 (multi-edition ISO for x64 devices)** from Microsoft and save it to `.local/Win11.iso` (or pass `WIN11_ISO=/path/to/Win11.iso`).
2. Fetch VirtIO drivers and optionally extract the host OEM ACPI `MSDM` table:

```bash
make fetch-virtio
make extract-msdm   # optional, requires sudo; installs /var/lib/libvirt/images/msdm-win11-dev.bin
```

### 3. Set Environment Variables & Create the VM

Set the local `dev` Administrator password (and optionally a Windows 11 product key if not relying solely on ACPI `MSDM`) via environment variables (or in a gitignored `.env` file):

```bash
export DEV_PASSWORD="your-dev-vm-password"
# export WIN11_PRODUCT_KEY="XXXXX-XXXXX-XXXXX-XXXXX-XXXXX"  # optional

make create-vm
make gui            # opens virt-manager
```

### 4. Snapshot & Test `winbearable`

Once Windows reaches the desktop and finishes `C:\bootstrap.ps1` (reboot once with `make reboot` so WSL2/VirtIO drivers are active):

```bash
make snapshot-clean
```

Connect anytime via:

```bash
make rdp            # FreeRDP (dynamic resolution + clipboard)
make ssh            # OpenSSH (dev@<vm-ip>)
make gui            # virt-manager
```

Revert back to the clean baseline after testing:

```bash
make revert-clean
```

---

## 🛠️ Make Targets

| Target | Description |
| :--- | :--- |
| `make install-hooks` | Enable `.githooks/pre-commit` (TruffleHog, Trivy, XML/bash/key checks) |
| `make security-scan` | Run all pre-commit security & validation checks manually |
| `make install-host` | Install QEMU/KVM, libvirt, `virt-manager`, `swtpm`, OVMF (`sudo`) |
| `make extract-msdm` | Copy `/sys/firmware/acpi/tables/MSDM` to `/var/lib/libvirt/images/` (`sudo`) |
| `make fetch-virtio` | Download `virtio-win.iso` into `.local/` |
| `make build-unattend` | Build `.local/unattend.iso` using `DEV_PASSWORD` / `WIN11_PRODUCT_KEY` |
| `make create-vm` | Define, boot, and auto-confirm CD boot for `win11-dev` |
| `make snapshot-clean` | Create `clean-base` snapshot |
| `make revert-clean` | Revert `win11-dev` to `clean-base` |
| `make gui` / `rdp` / `ssh` | Open `virt-manager`, FreeRDP, or SSH |
| `make start` / `stop` / `reboot` / `status` | Manage VM lifecycle and inspect IP |
| `make destroy` | Force power off `win11-dev` (`virsh destroy`, keeps VM and disk) |
| `make purge` | Undefine VM and delete `sda` disk (`qcow2`), preserving `.local/*.iso` |

---

## 🔐 Security & Privacy

- **Never store secrets or license keys in the repository.**
- `.local/`, `*.bin`, `*.iso`, `*.qcow2`, `*.fd`, `*.log`, and `.env` are gitignored via [`.gitignore`](.gitignore).
- Run `make install-hooks` after cloning so **TruffleHog**, **Trivy**, and the Windows product-key regex check run on every commit.

---

## 📄 License

This project is licensed under the [MIT License](LICENSE).

<p align="right">
  <a href="https://www.buymeacoffee.com/olofhellqvc">
    <img src="https://cdn.buymeacoffee.com/buttons/v2/default-yellow.png" alt="Buy Me a Coffee" height="48">
  </a>
</p>
