VM_NAME ?= win11-dev
VCPUS ?= 8
RAM_MB ?= 16384
DISK_GB ?= 100
WIN11_ISO ?= $(CURDIR)/.local/Win11.iso
VIRTIO_ISO ?= $(CURDIR)/.local/virtio-win.iso
UNATTEND_ISO ?= $(CURDIR)/.local/unattend.iso
MSDM_BIN ?= /var/lib/libvirt/images/msdm-$(VM_NAME).bin
-include .env
export DEV_PASSWORD WIN11_PRODUCT_KEY

SHARED_DIR ?= $(HOME)/git/winbearable
SNAPSHOT_NAME ?= clean-base
VM_IP ?= $(shell virsh --connect qemu:///system domifaddr $(VM_NAME) 2>/dev/null | awk '/ipv4/ {sub(/\/.*/, "", $$4); print $$4; exit}')

.PHONY: help install-hooks security-scan install-host extract-msdm fetch-virtio build-unattend create-vm start stop reboot status gui rdp ssh snapshot-clean revert-clean destroy purge

help:
	@echo "win11-dev-vm targets:"
	@echo "  make install-hooks   Configure git pre-commit hooks (.githooks)"
	@echo "  make security-scan   Run TruffleHog & Trivy security scans"
	@echo "  make install-host    Install QEMU/KVM, libvirt, virt-manager, swtpm, OVMF (sudo)"
	@echo "  make extract-msdm    Copy HP OEM ACPI MSDM table to .local/msdm.bin (sudo)"
	@echo "  make fetch-virtio    Download latest virtio-win.iso into .local/"
	@echo "  make build-unattend  Build .local/unattend.iso from unattend/ + scripts/"
	@echo "  make create-vm       Create and boot $(VM_NAME) (requires WIN11_ISO=...)"
	@echo "  make snapshot-clean  Create $(SNAPSHOT_NAME) snapshot for fast rollbacks"
	@echo "  make revert-clean    Revert $(VM_NAME) to $(SNAPSHOT_NAME) snapshot"
	@echo "  make start / stop    Start or gracefully shut down $(VM_NAME)"
	@echo "  make destroy         Force power off $(VM_NAME) (virsh destroy, keeps disk)"
	@echo "  make gui             Open virt-manager connected to qemu:///system"
	@echo "  make rdp / ssh       Connect via FreeRDP or OpenSSH"
	@echo "  make status          Show VM state and IP address"
	@echo "  make purge           Undefine VM and delete its OS disk (destructive!)"

install-hooks:
	git config core.hooksPath .githooks
	chmod +x .githooks/pre-commit
	@echo "Git hooks enabled (.githooks/pre-commit)."

security-scan:
	./.githooks/pre-commit

install-host:
	@if [ -x "$(HOME)/git/linux-scripts/install/fedora/install_kvm_virt.sh" ]; then \
		"$(HOME)/git/linux-scripts/install/fedora/install_kvm_virt.sh"; \
	else \
		sudo dnf install -y @virtualization virt-manager virt-viewer edk2-ovmf swtpm swtpm-tools virtiofsd xorriso freerdp curl && \
		sudo systemctl enable --now libvirtd && \
		sudo usermod -aG libvirt,kvm $(USER); \
	fi

extract-msdm:
	@echo "Installing /sys/firmware/acpi/tables/MSDM to $(MSDM_BIN) for QEMU (requires sudo)..."
	sudo install -m 0400 -o qemu -g qemu /sys/firmware/acpi/tables/MSDM $(MSDM_BIN)
	@echo "Installed OEM ACPI MSDM table to $(MSDM_BIN) (0400, qemu:qemu)."

fetch-virtio:
	@mkdir -p .local
	curl -fL -o $(VIRTIO_ISO) https://fedorapeople.org/groups/virt/virtio-win/direct-downloads/stable-virtio/virtio-win.iso
	@echo "Downloaded $(VIRTIO_ISO)."

build-unattend:
	@mkdir -p .local/unattend-src
	@cp unattend/autounattend.xml .local/unattend-src/autounattend.xml
	@cp scripts/bootstrap.ps1 .local/unattend-src/bootstrap.ps1
	@if [ -f "$(HOME)/.ssh/id_ed25519.pub" ]; then cp "$(HOME)/.ssh/id_ed25519.pub" .local/unattend-src/authorized_keys; fi
	@./scripts/render-unattend.sh .local/unattend-src/autounattend.xml
	@rm -f $(UNATTEND_ISO)
	xorriso -as mkisofs -J -R -V UNATTEND -o $(UNATTEND_ISO) .local/unattend-src
	@rm -rf .local/unattend-src
	@echo "Built $(UNATTEND_ISO)."

create-vm: build-unattend
	VM_NAME="$(VM_NAME)" \
	VCPUS="$(VCPUS)" \
	RAM_MB="$(RAM_MB)" \
	DISK_GB="$(DISK_GB)" \
	WIN11_ISO="$(WIN11_ISO)" \
	VIRTIO_ISO="$(VIRTIO_ISO)" \
	UNATTEND_ISO="$(UNATTEND_ISO)" \
	MSDM_BIN="$(MSDM_BIN)" \
	SHARED_DIR="$(SHARED_DIR)" \
	./scripts/create-vm.sh

start:
	virsh --connect qemu:///system start $(VM_NAME)

stop:
	virsh --connect qemu:///system shutdown $(VM_NAME)

reboot:
	virsh --connect qemu:///system reboot $(VM_NAME)

status:
	virsh --connect qemu:///system dominfo $(VM_NAME)
	@echo "IP: $(VM_IP)"

gui:
	nohup virt-manager --connect qemu:///system >/dev/null 2>&1 &

rdp:
	@test -n "$(VM_IP)" || (echo "VM IP not found yet. Is $(VM_NAME) running with Guest Agent?"; exit 1)
	xfreerdp3 /v:$(VM_IP) /u:dev /dynamic-resolution /clipboard || \
	xfreerdp /v:$(VM_IP) /u:dev /dynamic-resolution /clipboard

ssh:
	@test -n "$(VM_IP)" || (echo "VM IP not found yet. Is $(VM_NAME) running?"; exit 1)
	ssh dev@$(VM_IP)

snapshot-clean:
	virsh --connect qemu:///system snapshot-create-as $(VM_NAME) --name $(SNAPSHOT_NAME) --description "Clean Win11 dev baseline for winbearable testing"

revert-clean:
	virsh --connect qemu:///system snapshot-revert $(VM_NAME) --snapshotname $(SNAPSHOT_NAME)

destroy:
	virsh --connect qemu:///system destroy $(VM_NAME)

purge:
	-virsh --connect qemu:///system destroy $(VM_NAME)
	virsh --connect qemu:///system undefine $(VM_NAME) --nvram --snapshots-metadata --storage sda
