<h1 align="center">🪟 win11-dev-vm</h1>

<p align="center">
  <strong>Automated Windows 11 Pro KVM/libvirt dev VM on Fedora Linux — built for testing <a href="https://github.com/hellqvio86/winbearable">winbearable</a>, WSL2, and Hyper-V tweaks with qcow2 snapshot rollbacks.</strong>
</p>

<p align="center">
  <a href="https://github.com/hellqvio86/win11-dev-vm/actions/workflows/security.yml"><img src="https://github.com/hellqvio86/win11-dev-vm/actions/workflows/security.yml/badge.svg" alt="Security & Validation"></a>
  <img src="https://img.shields.io/badge/Windows_11-Pro_x64-0078D6?logo=windows&logoColor=white" alt="Windows 11 Pro x64">
  <img src="https://img.shields.io/badge/QEMU%2FKVM-libvirt_%2B_swtpm-6A5ACD?logo=qemu&logoColor=white" alt="QEMU/KVM + libvirt">
  <img src="https://img.shields.io/badge/Renovate-enabled-1A1F6C?logo=renovatebot&logoColor=white" alt="Renovate">
  <a href="https://opensource.org/licenses/MIT"><img src="https://img.shields.io/badge/License-MIT-yellow.svg" alt="License: MIT"></a>
</p>

---

## ✨ Features

- 🔒 **Full Windows 11 Compliance:** UEFI + Secure Boot (`OVMF`), virtual **TPM 2.0** (`swtpm`), verified on Fedora Linux 45 + libvirt `qemu:///system`.
- 🧠 **Nested Virtualization (`host-passthrough`):** Supports **WSL2** and **Hyper-V firewall** inside the guest VM for [`winbearable`](https://github.com/hellqvio86/winbearable) testing.
- 🔑 **Environment-Variable Secret Injection:** No secrets or license keys are committed to Git. `DEV_PASSWORD` and optional `WIN11_PRODUCT_KEY` are read from environment variables (or a gitignored `.env`) only when building `.local/unattend.iso` (mode `0600`).
- 🏷️ **Opt-In Host OEM `MSDM` Passthrough (`ENABLE_MSDM=0` default):** Disabled by default. When explicitly enabled (`ENABLE_MSDM=1`), copies `/sys/firmware/acpi/tables/MSDM` to `/var/lib/libvirt/images/msdm-win11-dev.bin` (`0400`, `qemu:qemu`) and passes `--sysinfo host`. *Microsoft OEM/digital activation inside a VM is not guaranteed.*
- 🤖 **Observable First-Boot Bootstrap (`C:\bootstrap-status.json`):** Installs VirtIO guest tools (`virtio-win-guest-tools.exe`, `spice-vdagent`, `QEMU-GA`), configures **scoped** SSH/RDP (`ALLOWED_SUBNET=192.168.122.0/24`), enables **WSL2**, installs `uv` + `Git`, and runs **Windows Update** (`PSWindowsUpdate` v2.2.1.5 with `UsoClient` fallback) + reboot when needed.
- 🖥️ **High-Res SPICE Display (`virtio` GPU):** Supports dynamic resizing in `virt-manager` (`View → Scale Display → Auto resize VM with window`).
- 📂 **Shared Workspace (`virtiofs`):** Mounts `~/git/winbearable` (`SHARED_DIR`) when present (explicitly reported in preflight).
- 📸 **Internal `qcow2` Snapshots:** `make snapshot-clean` and `make revert-clean` roll back the VM disk state (snapshots are internal to `qcow2` and are **not** durable backups).
- 🛡️ **Automated Tests & Security Gates:** `./tests/test_vm_scripts.sh`, **TruffleHog**, **Trivy**, and a Windows product-key regex guard in `.githooks/pre-commit` and GitHub Actions.

---

## ⚡ Quickstart

### 1. Install Host Virtualization Packages (One-Time)

```bash
make install-host
newgrp libvirt   # or log out and back in
make doctor      # verify KVM, libvirt, OVMF, swtpm, network, and disk space
```

*(Uses `dnf` on Fedora; pass `EXTERNAL_HOST_INSTALLER=/path/to/script.sh` to opt into a custom host script.)*

### 2. Download ISOs

1. Download the official **Windows 11 (multi-edition ISO for x64 devices)** from Microsoft and save it to `.local/Win11.iso` (or pass `WIN11_ISO=/path/to/Win11.iso`).
2. Fetch VirtIO drivers atomically (with SHA-256 verification when upstream `CHECKSUM` matches):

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

make config-summary   # optional: preflight check without creating VM
make create-vm
make gui              # opens virt-manager
```

> **⚠️ Credential Artifact Notice:** `.local/unattend.iso` contains your initial `DEV_PASSWORD` (and optional `WIN11_PRODUCT_KEY`) in plaintext `autounattend.xml` with `0600` permissions. `.gitignore` only prevents Git commits — once Windows Setup finishes, delete it with:
> ```bash
> make clean-artifacts
> ```

### 4. Snapshot & Test `winbearable`

Once `C:\bootstrap-status.json` reports `"state": "completed"` and the VM has finished its post-bootstrap reboot:

```bash
make snapshot-clean
make rdp   # or: make ssh
```

Revert to `clean-base` after testing:

```bash
make revert-clean
```

---

## 🛠️ Make Targets

| Target | Description |
| :--- | :--- |
| `make test` | Run automated shell, XML, preflight, and purge-guard tests |
| `make doctor` | Run read-only host virtualization diagnostics |
| `make config-summary` | Run preflight and print effective VM configuration (no secrets) |
| `make install-hooks` | Enable `.githooks/pre-commit` |
| `make security-scan` | Run `.githooks/pre-commit` manually |
| `make install-host` | Install Fedora QEMU/KVM, libvirt, `virt-manager`, `swtpm`, OVMF (`sudo`) |
| `make extract-msdm` | Opt-in: copy host ACPI `MSDM` to `/var/lib/libvirt/images/` (`sudo`) |
| `make fetch-virtio` | Atomically download `virtio-win.iso` + write `.meta` provenance |
| `make build-unattend` | Build `.local/unattend.iso` (`0600`) from `DEV_PASSWORD` / `WIN11_PRODUCT_KEY` |
| `make create-vm` | Preflight, define, and boot `win11-dev` |
| `make snapshot-clean` | Create internal `qcow2` snapshot `clean-base` (`FORCE=1` to replace) |
| `make revert-clean` | Revert `win11-dev` to `clean-base` |
| `make gui` / `rdp` / `ssh` | Open `virt-manager`, FreeRDP, or OpenSSH (waits for VM IP) |
| `make start` / `stop` / `reboot` / `status` | Manage VM lifecycle and inspect IP |
| `make destroy` | Force power off `win11-dev` (`virsh destroy`, keeps VM and disk) |
| `make clean-artifacts` | Remove `.local/unattend.iso`, generated XML, logs (add `CLEAN_MSDM=1` for MSDM) |
| `make purge` | **Destructive:** undefine VM and delete managed `.qcow2` disk (preserves `.local/*.iso`) |

---

## 🔧 Troubleshooting

- **`Permission denied` opening `.local/*.iso` under `$HOME`:** Fedora sets `$HOME` to `0700`. `create-vm.sh` runs `setfacl -m u:qemu:--x "$HOME"` (traverse-only, no directory listing).
- **Inactive `default` libvirt network:** Run `virsh --connect qemu:///system net-start default && virsh --connect qemu:///system net-autostart default`.
- **`make rdp` / `make ssh` times out waiting for IP:** Ensure `QEMU-GA` is running in Windows (`Get-Service QEMU-GA`), or pass `VM_IP=<ip>` explicitly.
- **Remote access on bridged networks:** By default SSH (`22`) and RDP (`3389`) are scoped to `ALLOWED_SUBNET=192.168.122.0/24` (libvirt NAT). Never expose `ALLOWED_SUBNET=any` on untrusted networks.
- **OS disk uses SATA (`DISK_BUS=sata`):** Deliberate choice because Windows 11 WinPE includes native AHCI drivers and avoids `0x80070103` WinPE PnP failures; VirtIO drivers are installed in `bootstrap.ps1`.

---

## 🔐 Security & Privacy

- **Never store secrets or license keys in the repository.**
- `.local/`, `*.bin`, `*.iso`, `*.qcow2`, `*.fd`, `*.log`, and `.env` are gitignored via [`.gitignore`](.gitignore) (Git ignore rules only prevent commits; use `make clean-artifacts` to remove local credential ISOs).
- Run `make install-hooks` so **TruffleHog**, **Trivy**, `./tests/test_vm_scripts.sh`, and the Windows product-key check run on every commit.

---

## 📄 License

This project is licensed under the [MIT License](LICENSE).

<p align="right">
  <a href="https://www.buymeacoffee.com/olofhellqvc">
    <img src="https://cdn.buymeacoffee.com/buttons/v2/default-yellow.png" alt="Buy Me a Coffee" height="48">
  </a>
</p>
