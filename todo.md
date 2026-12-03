# Critical Review — win11-dev-vm

> **Purpose:** Agent-consumable remediation plan for the `win11-dev-vm` repository.
>
> **Review scope:** Repository snapshot supplied as `win11-dev-vm-main.zip`. Reviewed the Makefile, shell scripts, PowerShell bootstrap, unattended XML, Git hooks, GitHub Actions workflow, Renovate configuration, ignore rules, and README.
>
> **Review constraints:** Findings are based on static inspection. The VM was not provisioned and no Windows installation, libvirt operation, or host integration was executed. Items marked as risks should be verified against the supported Fedora/libvirt versions before changing behavior.

## Executive assessment

The repository is a useful personal automation prototype, but it is not yet a robust, repeatable VM provisioning tool. It relies on implicit host state, exposes credentials through several provisioning artifacts, has weak failure handling around destructive operations, and has no meaningful automated tests for the generated VM definition or Windows bootstrap.

The most important architectural improvement is to make provisioning **deterministic, observable, and safe to rerun**. Keep the project small: this does not need a framework, a large Python package, or an elaborate CI matrix. It needs explicit preflight checks, safe secret lifecycle handling, reliable VM state transitions, and focused tests around the scripts that make destructive or security-sensitive decisions.

## Priority legend

- **P0 — Critical:** Address before using this as a trusted environment or sharing it with others.
- **P1 — High:** Reliability, security, or destructive-operation issue likely to cause real failures.
- **P2 — Medium:** Maintainability, portability, operational clarity, or missing validation.
- **P3 — Low:** Useful polish; do not prioritize over correctness and safety.

---

# TODO

## P0 — Secret lifecycle and remote access

### [x] P0.1 Stop putting the VM password in process arguments

**Files:** `scripts/render-unattend.sh`, `Makefile`

The renderer invokes Python with `DEV_PASSWORD` as a command-line argument:

```bash
python3 - "$UNATTEND_XML" "$DEV_PASSWORD" "$WIN11_KEY"
```

Command-line arguments can be observable through process inspection while the command is running. This is avoidable exposure for a credential.

**Required changes:**
- Pass secret values through the child process environment or a securely opened file descriptor, not argv.
- Ensure the renderer never prints secret values, including on errors.
- Avoid shell tracing around secret-handling commands.
- Validate that required variables are present without echoing their contents.

**Acceptance criteria:**
- The password and product key do not appear in the renderer's process argument list.
- Error output and normal logs contain no secret values.
- A focused test verifies that missing values fail safely.

### [x] P0.2 Define and enforce the lifetime of plaintext unattended credentials

**Files:** `Makefile`, `scripts/render-unattend.sh`, `unattend/autounattend.xml`, `README.md`

The generated unattended ISO contains the local administrator password in plaintext in `autounattend.xml`. The ISO is retained under `.local/` after VM creation. The password is also configured for one automatic logon. `.gitignore` prevents accidental Git commits but does not protect the ISO from local users, backups, disk recovery, or other processes.

**Required changes:**
- Treat `.local/unattend.iso` as a credential-bearing artifact, not an ordinary build output.
- Document the exact exposure and cleanup behavior.
- Remove temporary source files on success and failure using reliable cleanup (`trap`).
- Add an explicit cleanup target for the generated unattended ISO and temporary source directory.
- Decide whether the ISO should be deleted automatically after the installer has consumed it. If automatic deletion cannot be made reliable, make the retained-artifact behavior explicit and provide a safe manual cleanup command.
- Consider changing the bootstrap flow so the initial password is rotated or the temporary provisioning credential is disabled after setup, if that fits the intended testing workflow.

**Acceptance criteria:**
- Temporary unattended source files are removed even when rendering or ISO creation fails.
- Users can reliably remove all generated credential-bearing artifacts.
- README clearly explains that the ISO contains plaintext credentials until deleted.
- No claim implies that Git ignore rules alone provide secret protection.

### [x] P0.3 Restrict and document guest remote-access exposure

**Files:** `scripts/bootstrap.ps1`, `unattend/autounattend.xml`, `README.md`

The bootstrap enables OpenSSH Server and creates an inbound TCP/22 firewall rule. The unattended configuration enables RDP and adds a Remote Desktop firewall group with `Profile=all`. These settings may expose administrative access to every network on which the VM is reachable.

**Required changes:**
- Make SSH and RDP exposure intentional and configurable rather than unconditional.
- Scope firewall rules to the intended network/profile and, where practical, the host-side subnet or trusted source addresses.
- Document the security implications of using the libvirt default network and any bridged network configuration.
- Do not silently enable broad inbound access as a side effect of provisioning.
- Verify that the OpenSSH authorized-keys path and ACL behavior work for the intended account type; the current code installs `administrators_authorized_keys`, which is not the ordinary per-user `dev` key path.

**Acceptance criteria:**
- Default remote-access behavior is explicitly documented and least-privilege.
- SSH and RDP can be disabled independently.
- Firewall rules are not broader than required.
- Key authentication is tested from the host, including the ACLs and account configuration.

## P1 — Provisioning correctness and reliability

### [x] P1.1 Add a real preflight phase before creating or modifying a VM

**Files:** `scripts/create-vm.sh`, `Makefile`

The create script checks that three files exist and that the VM name is unused, but it does not validate the host capabilities or several important assumptions. Failures can occur late, after XML generation or partial provisioning.

**Required changes:**
- Validate required commands: `virsh`, `virt-install`, `python3`, and any commands actually used by the selected configuration.
- Verify connectivity to `qemu:///system` and that the libvirt network named `default` exists and is active (or fail with a clear remediation message).
- Verify KVM availability and host virtualization support.
- Validate that the ISO files are readable by the QEMU/libvirt service account, not merely readable by the invoking user.
- Validate `VCPUS`, `RAM_MB`, and `DISK_GB` as positive integers and reject nonsensical values.
- Check available host resources and disk space before provisioning.
- Validate optional `MSDM_BIN` permissions and QEMU readability.
- Check whether `SHARED_DIR` exists and report clearly whether virtiofs will be enabled. Do not silently make an omitted shared folder look like a successful configured share.

**Acceptance criteria:**
- Invalid host state fails before `virt-install` is invoked.
- Each failed precondition has an actionable error message.
- A dry-run or preflight-only mode can report the planned configuration without defining or starting a VM.

### [x] P1.2 Make VM creation transactional and recoverable

**Files:** `scripts/create-vm.sh`

The script generates XML, defines the domain, starts it, and sends Enter repeatedly. It does not consistently clean up or explain partial failure states. A failure after `virsh define` can leave a defined VM even though the command exits unsuccessfully.

**Required changes:**
- Track whether generated XML and a domain definition have been created.
- On failure, report exactly which resources were created and how to recover.
- Do not automatically delete a VM or disk during generic error cleanup.
- Replace the fixed five-second blind Enter loop with a deterministic boot/install approach, or make the behavior configurable and verify the domain is running before sending keys.
- Check and report the result of `virsh start`, `send-key`, and domain state inspection.
- Keep generated XML for diagnostics when provisioning fails; do not discard the only useful failure artifact.

**Acceptance criteria:**
- Failure at each provisioning stage produces a clear, recoverable state.
- The script never silently leaves a partially created VM.
- Keyboard injection is not treated as proof that Windows setup started.

### [x] P1.3 Fix destructive VM cleanup semantics

**Files:** `Makefile`

`purge` force-stops the VM, undefines it, and asks libvirt to delete storage using `--storage sda`. This assumes that `sda` is a valid storage volume identifier for the installed libvirt/virsh version and that the VM's OS disk is the only storage that should be removed. That assumption needs to be verified; the target name is not necessarily a libvirt volume name.

**Required changes:**
- Resolve the actual disk source path from the domain XML before undefining the domain.
- Confirm that the resolved disk is the expected project-managed qcow2 disk before deleting it.
- Refuse to delete external ISO files, shared folders, or arbitrary user data.
- Require an explicit confirmation for destructive purge, with a documented non-interactive override for automation.
- Handle an already-stopped or already-undefined VM cleanly.
- Distinguish `destroy` (force power-off) from graceful shutdown and from full purge.

**Acceptance criteria:**
- Purge deletes only the intended VM disk and domain metadata.
- A missing VM does not cause confusing cascading errors.
- A test with a disk path outside the expected managed location is refused.
- README accurately describes what is and is not deleted.

### [x] P1.4 Make the PowerShell bootstrap fail accurately and be rerunnable

**File:** `scripts/bootstrap.ps1`

The bootstrap is mostly a sequence of side effects. Several installers' exit codes are ignored, and the script can continue after a required component failed. The `$updateRebooted` variable is set but never used. The script always reboots at the end, regardless of whether a reboot is required or whether the bootstrap is being rerun.

**Required changes:**
- Add a small helper for running external installers that checks `$LASTEXITCODE` and throws on failure where failure is material.
- Check Windows capability installation results and service state.
- Make each step safe to rerun: detect installed drivers/tools, capabilities, services, firewall rules, and packages.
- Use `try/finally` to stop the transcript and ensure logs close even on failure.
- Record a clear success/failure status for each major phase.
- Reboot only when required, and make the reboot behavior explicit/configurable.
- Remove the unused `$updateRebooted` variable or implement the intended logic.
- Ensure the script returns a non-zero exit status on fatal failures.

**Acceptance criteria:**
- A failed required installation causes a visible bootstrap failure.
- Rerunning the bootstrap does not create duplicate rules or corrupt the system.
- Transcript logging closes on both success and failure.
- Reboot behavior is deterministic and documented.

### [x] P1.5 Make Windows Update behavior deterministic

**File:** `scripts/bootstrap.ps1`

The script installs `PSWindowsUpdate` from PSGallery after marking the repository trusted, then runs `Get-WindowsUpdate -AcceptAll -Install -IgnoreReboot`. If that fails, it invokes `UsoClient` commands and treats command invocation as the fallback, but does not verify that updates were actually installed. The current `$updateRebooted` flag does not affect the final reboot.

**Required changes:**
- Define whether the bootstrap must install all available updates or only trigger an update cycle.
- Log update results and distinguish "scan/download/install initiated" from "updates installed successfully".
- Do not mark PSGallery trusted globally without explaining the scope and necessity.
- Pin or otherwise control the module version if repeatable provisioning is a goal.
- Add a bounded timeout / failure reporting strategy for update operations.
- Avoid claiming successful patching when the fallback only starts update client actions.

**Acceptance criteria:**
- Logs state what update operation was attempted and what outcome was observed.
- Failure to update is visible and does not masquerade as success.
- The bootstrap does not hang indefinitely without diagnostic output.

### [x] P1.6 Make the bootstrap script location and execution contract explicit

**Files:** `unattend/autounattend.xml`, `scripts/bootstrap.ps1`

The FirstLogonCommands command discovers a volume labelled `UNATTEND` and invokes `bootstrap.ps1`. The command assumes a drive letter is assigned and that the script is present and readable. There is no explicit validation or durable status marker to distinguish "not run", "running", "failed", and "completed".

**Required changes:**
- Validate the selected volume and script path before invocation.
- Write a machine-readable bootstrap status and preserve useful logs.
- Avoid running multiple bootstrap instances if setup is retried.
- Ensure the command's quoting and XML escaping are tested.
- Confirm that the bootstrap's forced reboot does not cause Windows first-logon setup to become stuck or rerun unexpectedly.

**Acceptance criteria:**
- Missing media or script produces a clear failure log.
- Bootstrap completion/failure can be determined after reboot.
- The first-logon command is validated against the generated unattended configuration.

### [x] P1.7 Correctly validate VirtIO driver and guest-agent installation

**File:** `scripts/bootstrap.ps1`

The script locates a volume by a label wildcard and tries the guest-tools EXE or MSI, then independently tries the QEMU guest-agent MSI. It does not check installer exit codes, verify that the expected services/drivers are installed, or clearly report when the VirtIO media is missing.

**Required changes:**
- Validate the ISO volume and expected installer paths.
- Check installer exit codes and log versions installed.
- Verify the QEMU Guest Agent service is installed and running after installation.
- Fail or emit a clearly classified warning depending on whether VirtIO tools are mandatory.
- Avoid installing overlapping guest components twice if the guest-tools bundle already installed the agent.

**Acceptance criteria:**
- Missing VirtIO media is not silently interpreted as successful setup.
- Installed component state is verified.
- Bootstrap logs show component versions and failures.

## P1 — VM configuration and isolation

### [x] P1.8 Make VM hardware configuration explicit and testable

**File:** `scripts/create-vm.sh`

The VM definition is assembled through a `virt-install` argument array, which is good, but key decisions are implicit or hard-coded: CPU model, firmware, TPM model, disk bus, network, graphics, and memory backing. The OS disk uses SATA even though VirtIO drivers are attached. That may be a deliberate installation compatibility choice, but it should be an explicit trade-off rather than an unexplained default.

**Required changes:**
- Document why the OS disk uses SATA; evaluate VirtIO storage with Windows Setup driver loading if performance matters.
- Explicitly define the firmware/secure-boot expectations and validate that the selected OVMF firmware supports them.
- Verify the chosen TPM model and backend against the supported Windows 11 guest configuration.
- Make the network model and libvirt network configurable or document why `default` is required.
- Define stable VM identity and hardware defaults in one place rather than scattering assumptions.
- Capture the generated domain XML as a testable build artifact.

**Acceptance criteria:**
- The generated XML contains the intended firmware, Secure Boot, TPM 2.0, CPU, disk, network, and display configuration.
- Unsupported host configurations fail with a useful message.
- The SATA/VirtIO choice is documented and deliberate.

### [x] P1.9 Review host OEM MSDM passthrough as a high-risk optional feature

**Files:** `Makefile`, `scripts/create-vm.sh`, `README.md`

The project extracts the host ACPI MSDM table and injects it into a VM. This is a sensitive host identity/licensing artifact. The current feature is optional, but the README presents it as a normal activation convenience. The implementation also combines `--sysinfo host` with a QEMU `-acpitable` injection, and this needs validation against the actual QEMU/libvirt versions.

**Required changes:**
- Keep MSDM passthrough disabled by default.
- Clearly explain that host firmware licensing data is being copied into a guest and that activation rights/behavior are not guaranteed.
- Avoid copying or retaining the table unless the user explicitly opts in.
- Verify QEMU can read the file under the configured ownership and SELinux policy.
- Validate generated XML and actual QEMU startup with this feature enabled.
- Add a cleanup command for the extracted table and explain that deleting the copy does not revoke any copy already made elsewhere.

**Acceptance criteria:**
- No MSDM artifact is created unless explicitly requested.
- The feature's security/licensing implications are prominent.
- Both enabled and disabled configurations are validated.
- Failure to inject MSDM does not leave a misleading partially configured VM.

## P2 — Maintainability, portability, and operational quality

### [x] P2.1 Remove hidden dependence on a personal host repository

**File:** `Makefile`

`install-host` silently prefers `$(HOME)/git/linux-scripts/install/fedora/install_kvm_virt.sh` if present. This makes behavior differ between hosts and is not documented in the project README. A clone on another Fedora machine follows a different installation path.

**Required changes:**
- Make the external installer an explicit opt-in variable or target.
- Keep the repository's documented installation path deterministic.
- Print which installation path is selected.
- Document host package and service assumptions.

**Acceptance criteria:**
- The default behavior is identical on machines regardless of whether the personal `linux-scripts` repository exists.
- Any external installer integration is explicit.

### [x] P2.2 Harden Makefile argument handling and command portability

**File:** `Makefile`

Several variable expansions are unquoted in shell commands, including paths and values passed to `virsh`, `curl`, `xorriso`, and SSH/RDP. This can break on paths containing spaces and may create argument injection risks when variables contain shell metacharacters. The Makefile also assumes specific command names such as `xfreerdp3` and falls back to `xfreerdp`.

**Required changes:**
- Quote shell arguments consistently.
- Use Make variables safely and avoid constructing shell fragments from untrusted values.
- Validate required client binaries before attempting connections.
- Check that the selected FreeRDP executable supports the flags used.
- Keep commands readable; do not introduce a wrapper framework just to quote arguments.

**Acceptance criteria:**
- Paths containing spaces work for supported path variables.
- Missing client tools produce actionable errors.
- ShellCheck or equivalent static checks pass for shell scripts.

### [x] P2.3 Improve artifact and configuration ownership

**Files:** `Makefile`, `scripts/create-vm.sh`, `.gitignore`

The generated XML and other runtime artifacts are written into `.local/`, but their ownership, permissions, retention, and diagnostic purpose are not defined. The `setfacl` call grants the `qemu` user traversal permission on the home directory and ignores errors; it does not ensure the ISO files and all parent directories are accessible.

**Required changes:**
- Define which generated artifacts are sensitive, temporary, or useful diagnostics.
- Set restrictive permissions on secret-bearing files and directories.
- Prefer a dedicated libvirt-readable staging directory over changing permissions on the user's home directory.
- Check ACL changes and report failures rather than silently ignoring them.
- Document SELinux labeling expectations for Fedora.

**Acceptance criteria:**
- The QEMU service account receives only the access it needs.
- Permission failures are diagnosed before VM creation.
- Secret-bearing artifacts are not world-readable.

### [x] P2.4 Make snapshot operations safe and understandable

**File:** `Makefile`

The snapshot targets assume the VM exists, is in a suitable state, and that libvirt can create/revert the requested snapshot. The snapshot is created with a fixed description but no validation that the guest has completed setup or is in a clean state.

**Required changes:**
- Check domain existence and state before snapshot/revert.
- Prevent accidental replacement or ambiguity when the snapshot already exists.
- Explain whether snapshots are internal qcow2 snapshots and the implications for disk format and performance.
- Provide a clear error if the VM is running and the operation is unsupported or unsafe.
- Document that a snapshot is not a backup.

**Acceptance criteria:**
- Snapshot and revert fail safely with clear state-specific errors.
- Users cannot mistake a snapshot for a durable backup.
- Existing snapshot behavior is explicit.

### [x] P2.5 Improve VM IP discovery and connection reliability

**File:** `Makefile`

`VM_IP` is computed at Make parse time from `virsh domifaddr`. This can be empty before the guest agent reports an address, and it may not work for every network configuration. RDP and SSH then fail immediately.

**Required changes:**
- Resolve the address at command execution time.
- Retry for a bounded period when the guest is booting.
- Report whether the guest agent is missing, the VM is stopped, or no address was found.
- Support an explicit `VM_IP` override.
- Do not assume the default libvirt network if the network becomes configurable.

**Acceptance criteria:**
- `make rdp` and `make ssh` wait briefly for a guest address and then fail with a useful explanation.
- Explicit IP override works.
- No indefinite polling.

### [x] P2.6 Add focused automated tests for the dangerous logic

**Files:** new `tests/`, `Makefile`, `.github/workflows/security.yml`

The current checks validate shell syntax and parse the source unattended XML, but do not test rendered XML, generated domain XML, Make target behavior, cleanup, or destructive-operation safeguards. The CI workflow only runs security scans.

**Required changes:**
- Add shell-level tests using stubbed `virsh` and `virt-install` commands to verify preflight, argument construction, and failure handling without provisioning a real VM.
- Test unattended rendering with representative password/key values, XML metacharacters, missing values, and cleanup on failure.
- Validate the generated unattended XML after substitution, not only the template.
- Test that purge refuses unexpected disk paths.
- Add a CI job for shell linting and focused tests.
- Keep integration tests optional and host-gated; do not make CI require KVM, Windows ISOs, or a Windows license.

**Acceptance criteria:**
- Tests run in ordinary GitHub-hosted Linux CI without a hypervisor.
- Destructive operations are tested with stubs and temporary fixtures.
- Generated XML is parsed successfully.
- Test failures block CI.

### [x] P2.7 Improve security scanning consistency

**Files:** `.githooks/pre-commit`, `.github/workflows/security.yml`, `renovate.json`

The local hook and CI use different TruffleHog versions and execution modes. The hook requires Docker and runs scans against the repository filesystem/history path; CI uses pinned GitHub Action SHAs. The hook's product-key check uses `git grep`, which checks tracked content rather than necessarily checking only the staged diff. It can also miss staged content in some workflows and does not inspect generated artifacts ignored by Git.

**Required changes:**
- Align tool versions and scan semantics where practical.
- Decide whether the local hook should scan the full working tree, staged content, or Git history, and make that behavior explicit.
- Keep CI as the authoritative security gate; local hooks should not be the only protection.
- Add XML and shell validation to CI.
- Add a targeted test for the product-key detector, including false-positive handling.
- Ensure the product-key check is not presented as a complete secret scanner.

**Acceptance criteria:**
- Local and CI scan behavior is documented and intentionally consistent.
- CI validates shell syntax and XML.
- Product-key detection has a testable, documented scope.

### [x] P2.8 Validate downloaded VirtIO media

**File:** `Makefile`

`fetch-virtio` downloads a mutable `stable-virtio` ISO URL directly to the target path. There is no checksum/signature verification, version record, or atomic replacement. A failed/interrupted download can leave a partial artifact.

**Required changes:**
- Download to a temporary file and rename only after successful completion.
- Record the download source and date/version in a small metadata file or command output.
- Verify a checksum or signature if the upstream project publishes a trustworthy verification mechanism.
- Do not invent or hard-code a checksum that is not independently maintained.

**Acceptance criteria:**
- Failed downloads do not replace a previously valid ISO.
- The provenance/version of the ISO is visible.
- Integrity verification is performed when an authoritative checksum is available.

### [x] P2.9 Improve documentation accuracy and operator guidance

**File:** `README.md`

The README is clear and approachable, but some descriptions are stronger than the implementation guarantees. Examples include "instant" rollback, "zero secrets" (the generated ISO contains plaintext credentials), and automatic Windows Update completion. It also does not explain the consequences of enabling SSH/RDP or the limitations of MSDM passthrough.

**Required changes:**
- Correct claims about secret storage, update completion, snapshot behavior, and activation.
- Document supported Fedora/libvirt versions or the minimum known-good environment.
- Add a troubleshooting section for libvirt permissions, SELinux, inactive default network, guest-agent/IP discovery, Secure Boot/OVMF, and Windows setup not seeing a disk.
- Document cleanup of generated secrets and artifacts.
- Explain which operations are destructive and exactly what `purge` removes.

**Acceptance criteria:**
- Every documented guarantee is backed by implementation or qualified appropriately.
- A new user can diagnose common setup failures without reading every script.
- Security-sensitive behavior is not hidden in implementation details.

## P3 — Optional improvements (after P0–P2)

### [x] P3.1 Add a configuration summary command

Print the effective VM name, CPU, memory, disk size, ISO paths, network, shared directory status, firmware/TPM choices, and optional MSDM state without printing secrets.

### [x] P3.2 Add a `doctor` target

Provide read-only diagnostics for required commands, KVM, libvirt connectivity, default network, firmware availability, QEMU permissions, SELinux, disk space, and guest-agent tooling.

### [x] P3.3 Add an explicit `clean-artifacts` target

Remove generated temporary XML, unattended ISO, logs, and optional MSDM copy only after showing exactly what will be removed. Keep downloaded Windows/VirtIO ISOs unless the user explicitly requests their deletion.

### [x] P3.4 Support multiple VM names without hard-coded guest identity

The shell script accepts `VM_NAME`, but the unattended XML hard-codes `ComputerName` to `win11-dev`. Make the guest hostname configurable and safely render it into XML, or document that only one fixed VM identity is supported.

### [x] P3.5 Add structured provisioning logs

Use consistent timestamps and phase labels across shell and PowerShell. Preserve useful diagnostics without logging credentials, product keys, or sensitive host firmware data.

---

# Suggested implementation order

Agents should work in small, independently reviewable changes. Do not attempt a broad rewrite.

1. **P0.1–P0.2:** Remove argv secret exposure and define credential-bearing artifact cleanup.
2. **P1.3:** Make purge safe before adding more lifecycle automation.
3. **P0.3:** Restrict SSH/RDP exposure and verify authorized-key behavior.
4. **P1.1–P1.2:** Add preflight and recoverable VM creation.
5. **P1.4–P1.7:** Make Windows bootstrap observable, fail accurately, and rerunnable.
6. **P1.8–P1.9:** Validate VM hardware XML and isolate optional MSDM behavior.
7. **P2.1–P2.5:** Remove host-specific assumptions and improve operator commands.
8. **P2.6–P2.8:** Add focused tests and align CI/security/download validation.
9. **P2.9 and P3:** Update documentation and add optional diagnostics.

## Definition of done

The project should not be considered mature until all of the following are true:

- [x] No credential or product key is exposed in process arguments or ordinary logs.
- [x] Generated unattended media is explicitly treated as sensitive and has a reliable cleanup path.
- [x] SSH/RDP exposure is deliberate, configurable, and documented.
- [x] Preflight catches missing host dependencies and invalid configuration before domain creation.
- [x] VM creation failures leave a clear, recoverable state.
- [x] Purge resolves and validates the actual disk path and cannot delete arbitrary storage.
- [x] Bootstrap checks installer outcomes, is safe to rerun, and reports completion/failure after reboot.
- [x] Generated unattended XML and libvirt domain XML are validated by automated tests.
- [x] CI runs shell/XML validation and focused tests without requiring KVM or Windows media.
- [x] README statements match actual behavior and clearly describe security and destructive-operation boundaries.

## Reviewer notes

- The use of Bash argument arrays in `create-vm.sh` is a good foundation; preserve that approach.
- The project is appropriately small. Prefer targeted scripts and tests over introducing a general-purpose provisioning framework.
- Do not add tests that merely execute every command for coverage. Prioritize tests around secrets, XML rendering, domain definition, failure recovery, and destructive storage deletion.
- Do not claim Windows 11 installation, Secure Boot, TPM, WSL2, Hyper-V, or virtiofs works end-to-end until it has been exercised on a supported Fedora/libvirt host.
