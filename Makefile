-include .env
export DEV_PASSWORD WIN11_PRODUCT_KEY

VM_NAME ?= win11-dev
VM_HOSTNAME ?= $(VM_NAME)
VM_USER ?= $(USER)
VCPUS ?= 8
RAM_MB ?= 16384
DISK_GB ?= 100
VM_NETWORK ?= default
DISK_BUS ?= sata
VIDEO_MODEL ?= virtio
WIN11_ISO ?= $(CURDIR)/.local/Win11.iso
VIRTIO_ISO ?= $(CURDIR)/.local/virtio-win.iso
UNATTEND_ISO ?= $(CURDIR)/.local/unattend.iso
ENABLE_MSDM ?= 0
MSDM_BIN ?= /var/lib/libvirt/images/msdm-$(VM_NAME).bin
SHARED_DIR ?= $(HOME)/git/winbearable
SNAPSHOT_NAME ?= clean-base
ENABLE_SSH ?= 1
ENABLE_RDP ?= 1
ALLOWED_SUBNET ?= 192.168.122.0/24
RUN_WINDOWS_UPDATE ?= 1
REBOOT_AFTER_BOOTSTRAP ?= 1
EXTERNAL_HOST_INSTALLER ?=

.PHONY: help test doctor config-summary install-hooks security-scan install-host extract-msdm fetch-virtio build-unattend create-vm start stop reboot status gui rdp ssh snapshot-clean revert-clean destroy purge clean-artifacts

help:
	@echo "win11-dev-vm targets:"
	@echo "  make test            Run automated shell & XML test suite"
	@echo "  make doctor          Run read-only host virtualization diagnostics"
	@echo "  make config-summary  Print effective VM configuration (preflight only)"
	@echo "  make install-hooks   Configure git pre-commit hooks (.githooks)"
	@echo "  make security-scan   Run TruffleHog & Trivy security scans"
	@echo "  make install-host    Install QEMU/KVM, libvirt, virt-manager, swtpm, OVMF (sudo)"
	@echo "  make extract-msdm    Copy HP OEM ACPI MSDM table to /var/lib/libvirt/images/ (sudo)"
	@echo "  make fetch-virtio    Download virtio-win.iso atomically into .local/"
	@echo "  make build-unattend  Build .local/unattend.iso (mode 0600) from env secrets"
	@echo "  make create-vm       Preflight, define, and boot $(VM_NAME)"
	@echo "  make snapshot-clean  Create internal $(SNAPSHOT_NAME) snapshot"
	@echo "  make revert-clean    Revert $(VM_NAME) to $(SNAPSHOT_NAME) snapshot"
	@echo "  make start / stop    Start or gracefully shut down $(VM_NAME)"
	@echo "  make destroy         Force power off $(VM_NAME) (virsh destroy, keeps disk)"
	@echo "  make gui             Open virt-manager connected to qemu:///system"
	@echo "  make rdp / ssh       Connect via FreeRDP or OpenSSH"
	@echo "  make status          Show VM state and IP address"
	@echo "  make clean-artifacts Remove generated .local/unattend.iso and XML/logs"
	@echo "  make purge           Undefine VM and delete managed qcow2 disk (destructive!)"

test:
	./tests/test_vm_scripts.sh

doctor:
	VM_NAME="$(VM_NAME)" VM_NETWORK="$(VM_NETWORK)" ./scripts/doctor.sh

config-summary:
	VM_NAME="$(VM_NAME)" VM_HOSTNAME="$(VM_HOSTNAME)" VCPUS="$(VCPUS)" RAM_MB="$(RAM_MB)" \
	DISK_GB="$(DISK_GB)" VM_NETWORK="$(VM_NETWORK)" DISK_BUS="$(DISK_BUS)" VIDEO_MODEL="$(VIDEO_MODEL)" \
	WIN11_ISO="$(WIN11_ISO)" VIRTIO_ISO="$(VIRTIO_ISO)" UNATTEND_ISO="$(UNATTEND_ISO)" \
	ENABLE_MSDM="$(ENABLE_MSDM)" MSDM_BIN="$(MSDM_BIN)" SHARED_DIR="$(SHARED_DIR)" \
	./scripts/create-vm.sh --preflight-only

install-hooks:
	git config core.hooksPath .githooks
	chmod +x .githooks/pre-commit scripts/*.sh tests/*.sh
	@echo "Git hooks enabled (.githooks/pre-commit)."

security-scan:
	./.githooks/pre-commit

install-host:
	@if [ -n "$(EXTERNAL_HOST_INSTALLER)" ]; then \
		echo "Using external host installer: $(EXTERNAL_HOST_INSTALLER)"; \
		"$(EXTERNAL_HOST_INSTALLER)"; \
	else \
		echo "Using standard Fedora dnf host installation..."; \
		sudo dnf install -y @virtualization virt-manager virt-viewer edk2-ovmf swtpm swtpm-tools virtiofsd xorriso freerdp curl && \
		sudo systemctl enable --now libvirtd && \
		sudo groupadd -f libvirt && \
		sudo groupadd -f kvm && \
		sudo usermod -aG libvirt,kvm "$(USER)" && \
		echo "Note: Log out and back in (or run 'newgrp libvirt') for group membership to take effect."; \
	fi

extract-msdm:
	@echo "Installing /sys/firmware/acpi/tables/MSDM to $(MSDM_BIN) for QEMU (requires sudo)..."
	sudo install -m 0400 -o qemu -g qemu /sys/firmware/acpi/tables/MSDM "$(MSDM_BIN)"
	@echo "Installed OEM ACPI MSDM table to $(MSDM_BIN) (0400, qemu:qemu)."

fetch-virtio:
	VIRTIO_ISO="$(VIRTIO_ISO)" ./scripts/fetch-virtio.sh

build-unattend:
	UNATTEND_ISO="$(UNATTEND_ISO)" VM_HOSTNAME="$(VM_HOSTNAME)" VM_USER="$(VM_USER)" \
	ENABLE_SSH="$(ENABLE_SSH)" ENABLE_RDP="$(ENABLE_RDP)" ALLOWED_SUBNET="$(ALLOWED_SUBNET)" \
	RUN_WINDOWS_UPDATE="$(RUN_WINDOWS_UPDATE)" REBOOT_AFTER_BOOTSTRAP="$(REBOOT_AFTER_BOOTSTRAP)" \
	./scripts/build-unattend.sh

create-vm: build-unattend
	VM_NAME="$(VM_NAME)" VM_HOSTNAME="$(VM_HOSTNAME)" VCPUS="$(VCPUS)" RAM_MB="$(RAM_MB)" \
	DISK_GB="$(DISK_GB)" VM_NETWORK="$(VM_NETWORK)" DISK_BUS="$(DISK_BUS)" VIDEO_MODEL="$(VIDEO_MODEL)" \
	WIN11_ISO="$(WIN11_ISO)" VIRTIO_ISO="$(VIRTIO_ISO)" UNATTEND_ISO="$(UNATTEND_ISO)" \
	ENABLE_MSDM="$(ENABLE_MSDM)" MSDM_BIN="$(MSDM_BIN)" SHARED_DIR="$(SHARED_DIR)" \
	./scripts/create-vm.sh

start:
	virsh --connect qemu:///system start "$(VM_NAME)"

stop:
	virsh --connect qemu:///system shutdown "$(VM_NAME)"

reboot:
	virsh --connect qemu:///system reboot "$(VM_NAME)"

status:
	virsh --connect qemu:///system dominfo "$(VM_NAME)"
	@VM_NAME="$(VM_NAME)" ./scripts/vm-connect.sh ip 2>/dev/null | xargs -I{} echo "IP: {}" || echo "IP: <unavailable>"

gui:
	nohup virt-manager --connect qemu:///system >/dev/null 2>&1 &

rdp:
	VM_NAME="$(VM_NAME)" VM_USER="$(VM_USER)" VM_IP="$(VM_IP)" ./scripts/vm-connect.sh rdp

ssh:
	VM_NAME="$(VM_NAME)" VM_USER="$(VM_USER)" VM_IP="$(VM_IP)" ./scripts/vm-connect.sh ssh

snapshot-clean:
	VM_NAME="$(VM_NAME)" FORCE="$(FORCE)" ./scripts/snapshot-vm.sh create "$(SNAPSHOT_NAME)"

revert-clean:
	VM_NAME="$(VM_NAME)" ./scripts/snapshot-vm.sh revert "$(SNAPSHOT_NAME)"

destroy:
	virsh --connect qemu:///system destroy "$(VM_NAME)"

clean-artifacts:
	VM_NAME="$(VM_NAME)" UNATTEND_ISO="$(UNATTEND_ISO)" MSDM_BIN="$(MSDM_BIN)" \
	CLEAN_MSDM="$(CLEAN_MSDM)" FORCE="$(FORCE)" ./scripts/clean-artifacts.sh

purge:
	VM_NAME="$(VM_NAME)" FORCE="$(FORCE)" ./scripts/purge-vm.sh
