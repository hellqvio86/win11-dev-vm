# Critical Review — win11-dev-vm (current tree)

> **Purpose:** Agent-consumable remediation plan for the `win11-dev-vm` repository.
>
> **Review scope:** Static inspection of the repository snapshot (`win11-dev-vm-main.zip`): Makefile, all scripts under `scripts/`, `unattend/autounattend.xml`, `tests/test_vm_scripts.sh`, `.githooks/pre-commit`, `.github/workflows/security.yml`, Renovate/Dependabot config, and README.
>
> **Constraints:** No VM was provisioned. No live libvirt, Windows Setup, or host integration was executed. Findings marked as risks should be verified against the target Fedora + libvirt versions before behavioral changes.

## Executive assessment

The project is a practical personal automation for a Windows 11 Pro KVM/libvirt dev VM aimed at nested virt (WSL2/Hyper-V) and winbearable testing. Several important security and reliability issues from an earlier design generation have already been addressed:

- Secrets are passed via environment, not argv.
- Unattended ISO is built with `umask 077` / mode `0600` and has explicit cleanup.
- SSH/RDP firewall rules are subnet-scoped and configurable.
- Purge resolves the real disk path and refuses unmanaged paths.
- Preflight validates KVM, libvirt connectivity, network activity, resource bounds, and disk space.
- Bootstrap writes structured status to `C:\bootstrap-status.json` and uses a lock file.
- VirtIO download is atomic and attempts SHA-256 verification against upstream CHECKSUM.
- CI runs shell/XML tests, TruffleHog, and Trivy.

It is still not a robust, repeatable provisioning tool. Remaining gaps cluster around:

1. **Incomplete observability and recovery of the Windows first-boot path** (the hardest part to get right).
2. **Thin automated tests** that do not exercise the real XML generation or domain definition contract.
3. **Host and guest assumptions** that will fail on non-default Fedora/libvirt layouts, SELinux, or missing guest-agent.
4. **Operator safety edges** around live snapshots, AutoLogon, and credential-bearing artifacts that outlive setup.
5. **Documentation claims** that still outrun implementation guarantees in places.

Keep the project small. Prefer explicit preflight, safe state transitions, focused tests, and accurate docs over frameworks or large refactors.

## Priority legend

- **P0 — Critical:** Fix before treating this as a trusted or shared environment.
- **P1 — High:** Reliability, security, or destructive-operation issue likely to cause real failures.
- **P2 — Medium:** Maintainability, portability, missing validation, or operator clarity.
- **P3 — Low:** Polish; do not prioritize over correctness and safety.

---

# TODO

## P0 — Remaining secret and access exposure

### [x] P0.1 Eliminate residual plaintext credential lifetime after first boot

**Files:** `scripts/build-unattend.sh`, `scripts/clean-artifacts.sh`, `unattend/autounattend.xml`, `scripts/bootstrap.ps1`, `README.md`

The unattended ISO still contains the administrator password in plaintext (`PlainText=true`) and enables a one-shot AutoLogon. The ISO is retained under `.local/` until the operator runs `make clean-artifacts`. There is no guest-side step that rotates or clears the provisioning password after bootstrap completes.

**Required changes:**
- Document the exact exposure window (ISO on host + password in guest SAM until rotated).
- After successful bootstrap, either:
  - rotate the local admin password to a new value supplied via a second channel, or
  - disable AutoLogon permanently and leave a clear post-bootstrap note that the initial password remains in force until the operator changes it.
- Make `clean-artifacts` the default post-create recommendation in the success path of `create-vm` / README, not only a later optional target.
- Consider deleting or zeroing the rendered `autounattend.xml` inside the ISO staging area before `xorriso` if a post-setup cleanup path can be made reliable; if not, keep the current explicit retention + cleanup model and stop implying stronger protection.

**Acceptance criteria:**
- README and create-vm success output state that `.local/unattend.iso` contains plaintext credentials until removed.
- Bootstrap status or log records whether AutoLogon was limited to one logon.
- Operators have a single documented command to remove all credential-bearing host artifacts.

### [x] P0.2 Verify and harden guest SSH key installation path

**Files:** `scripts/bootstrap.ps1`, `scripts/build-unattend.sh`

When `~/.ssh/id_ed25519.pub` exists it is copied into the unattend ISO and installed both as `C:\ProgramData\ssh\administrators_authorized_keys` and as the per-user `authorized_keys`. OpenSSH on Windows treats the administrators file specially; ACL and ownership mistakes silently fall back to password auth.

**Required changes:**
- Confirm the installed ACLs match current OpenSSH-for-Windows requirements for both the administrators file and the per-user file.
- Fail the SSH phase (or mark it `warn`) when no public key was supplied, instead of silently enabling password-only SSH.
- Document that password SSH remains available when no key is present, and that `ALLOWED_SUBNET` is the primary containment.
- Prefer ed25519; optionally accept `id_rsa.pub` / `id_ecdsa.pub` with an explicit preference order.

**Acceptance criteria:**
- Key-based login works from the host after bootstrap when a public key was provided.
- Missing key is visible in `bootstrap-status.json` and does not claim SSH is fully hardened.
- Firewall rule remains scoped to `ALLOWED_SUBNET`.

---

## P1 — Provisioning correctness and reliability

### [x] P1.1 Replace blind UEFI boot-key injection with a deterministic install trigger

**Files:** `scripts/create-vm.sh`

After `virsh start`, the script sends `KEY_ENTER` five times with one-second sleeps. This races the OVMF boot menu, does not confirm that Windows Setup actually started, and can send keys to the wrong screen if timing shifts.

**Required changes:**
- Prefer boot order that makes the Windows ISO the default boot device so the Enter loop is unnecessary, or
- Detect that the domain reached a stable running state and that the install media is attached, then send keys only if a configurable `AUTO_CONFIRM_BOOT=1` is set.
- Record whether key injection was attempted and whether the domain remained running.
- Document that operators should watch the first boot in `virt-manager` when automation is uncertain.

**Acceptance criteria:**
- Default path either needs no key injection or documents the residual race.
- Failure to start or unexpected stop during the boot prompt aborts with a clear message.
- No claim that key injection proves Setup has begun.

### [x] P1.2 Make bootstrap completion observable from the host

**Files:** `scripts/bootstrap.ps1`, `scripts/vm-connect.sh`, `Makefile`, new helper if needed

Bootstrap writes `C:\bootstrap-status.json`, but the host has no first-class way to wait for `"state": "completed"` or `"failed"`. Operators are told to wait and then snapshot; there is no `make wait-bootstrap` or equivalent.

**Required changes:**
- Add a host-side waiter that uses QEMU guest agent (`virsh qemu-agent-command` or `guest-file-read`) or SSH once the guest is reachable, polling `C:\bootstrap-status.json` until terminal state or timeout.
- Surface `needs_reboot` and require a post-reboot re-check when the first status is `completed` with reboot pending.
- Fail clearly when guest agent is missing (common before VirtIO tools finish installing).

**Acceptance criteria:**
- `make wait-bootstrap` (or documented equivalent) returns success only after a terminal completed state post-reboot when required.
- Timeout and missing guest-agent cases produce actionable errors.
- Snapshot guidance references the waiter, not a wall-clock guess.

### [x] P1.3 Harden Windows Update and package install failure modes

**Files:** `scripts/bootstrap.ps1`

PSWindowsUpdate is pinned to 2.2.1.5 and falls back to `UsoClient`. Failures are largely warnings; the overall state can still become `completed`. `winget` Git install treats non-zero exit as a soft warn. `irm | iex` for uv has no integrity pin.

**Required changes:**
- Treat hard failures of critical phases (VirtIO tools, QEMU-GA, optional but enabled SSH capability install) as bootstrap failure.
- Record distinct outcomes for Windows Update: `ok`, `partial`, `fallback`, `failed`, `skipped`.
- Pin or checksum the uv installer when practical; at minimum record the install method and version in status.
- Prefer winget/msi with explicit success codes over unconstrained `iex` where possible.

**Acceptance criteria:**
- `bootstrap-status.json` never reports `completed` when a required phase failed.
- Update and tooling phases have machine-readable outcomes.
- Re-running bootstrap after a partial failure is safe (lock + idempotent checks already help; extend them).

### [x] P1.4 Validate generated domain XML against expected Windows 11 shape

**Files:** `scripts/create-vm.sh`, `tests/test_vm_scripts.sh`

`virt-install --print-xml` output is defined as-is. There is no assertion that the result contains UEFI Secure Boot, TPM 2.0 emulator, q35, host-passthrough, the three CD-ROMs, or the optional virtiofs/MSDM bits.

**Required changes:**
- After generating XML (dry-run or real), parse it and assert required elements/attributes for the supported configuration.
- Keep the diagnostic XML on failure (already partially done).
- Add a unit/integration test that runs `create-vm.sh --dry-run` under stubs and checks the XML contract.

**Acceptance criteria:**
- Dry-run XML missing TPM, Secure Boot loader, or install order fails the test.
- Optional features (virtiofs, MSDM qemu:arg) appear only when enabled and are asserted when enabled.

### [x] P1.5 Snapshot and revert safety for running domains

**Files:** `scripts/snapshot-vm.sh`

Live internal snapshots are allowed with only a note. Revert does not check whether the domain is running or whether applications would be disrupted. Internal qcow2 snapshots are correctly documented as non-durable, but operational guidance is thin.

**Required changes:**
- Default `snapshot-create` path should recommend or require a clean shutdown unless `FORCE=1` or `ALLOW_LIVE_SNAPSHOT=1`.
- On revert, stop the domain first when it is running, or refuse with a clear message.
- Document that internal snapshots are not backups and that external backup strategy is out of scope.

**Acceptance criteria:**
- Live snapshot and running revert require an explicit override.
- README matches the implemented safety policy.

### [x] P1.6 ISO readability by the qemu service account

**Files:** `scripts/create-vm.sh`, `scripts/doctor.sh`

When ISOs live under `$HOME`, the script attempts `setfacl -m u:qemu:--x "$HOME"`. This is necessary but incomplete: the ISO files and intermediate directories also need to be readable by `qemu`, and SELinux contexts may still block access.

**Required changes:**
- Check that each ISO is readable by the qemu user (or world-readable) before define/start, not only that the invoking user can read them.
- Extend doctor to report DAC/ACL/SELinux state relevant to ISO access.
- Document the common failure mode (“permission denied” opening the Windows ISO) and the remediation (`setfacl`, move ISOs under `/var/lib/libvirt/images`, or `chcon`).

**Acceptance criteria:**
- Preflight fails early with an actionable message when qemu cannot read an ISO path.
- Doctor surfaces the most common permission blockers.

---

## P2 — Portability, tests, and operator experience

### [x] P2.1 Expand automated tests beyond syntax and a few stubs

**Files:** `tests/test_vm_scripts.sh`

Current coverage: `bash -n`, render-unattend secret non-leak + XML escape, invalid VCPUS rejection, purge refusal of unmanaged disk, product-key regex. Missing: dry-run XML contract, build-unattend staging/cleanup, snapshot argument handling, vm-connect IP resolution failure paths, bootstrap.ps1 static checks.

**Required changes:**
- Add dry-run XML assertions (P1.4).
- Test `build-unattend.sh` produces a 0600 ISO and removes the staging directory on success and on simulated failure.
- Test `purge-vm.sh` happy path against a stub that returns a path under the expected image dir (without deleting real disks).
- Optionally parse `bootstrap.ps1` with a PowerShell syntax check in CI when a Windows or pwsh runner is available; otherwise keep it out of the Linux-only job and document the gap.

**Acceptance criteria:**
- `make test` fails if any of the above contracts regress.
- CI remains usable on ubuntu-latest without requiring a real libvirt daemon.

### [x] P2.2 Align pre-commit and CI scanner versions

**Files:** `.githooks/pre-commit`, `.github/workflows/security.yml`, `renovate.json`

Pre-commit pins TruffleHog `3.99.9` and Trivy `0.76.2` via Docker tags. The workflow uses different commit SHAs for the GitHub Actions wrappers. Renovate is present but version drift between hook and workflow is likely.

**Required changes:**
- Single source of truth for scanner versions (env file, Makefile variables, or Renovate-managed pins consumed by both paths).
- Prefer the Action wrappers in CI and keep the Docker path for local pre-commit, or document why they differ.
- Ensure Dependabot/Renovate PRs update both locations.

**Acceptance criteria:**
- Local `make security-scan` and CI use the same effective scanner major/minor unless intentionally different and documented.

### [x] P2.3 Reduce Fedora-only assumptions in host install and paths

**Files:** `Makefile` (`install-host`), `scripts/doctor.sh`, `scripts/create-vm.sh`

`install-host` is Fedora `dnf`-centric. OVMF path check hard-codes `/usr/share/edk2/ovmf`. Libvirt image dir defaults to `/var/lib/libvirt/images`. This is acceptable for the stated target, but undocumented elsewhere.

**Required changes:**
- State supported host OS (Fedora N+) and libvirt URI explicitly in README.
- Allow `LIBVIRT_IMAGE_DIR` and OVMF discovery overrides consistently.
- Keep `EXTERNAL_HOST_INSTALLER` as the escape hatch; document its expected contract.

**Acceptance criteria:**
- README lists the tested host environment.
- Overrides for image dir and firmware location work without editing scripts.

### [x] P2.4 Locale and product edition hard-coding

**Files:** `unattend/autounattend.xml`

Input locale is Swedish (`041d`), UI is en-US, image name is hard-coded `Windows 11 Pro`. Time zone is `W. Europe Standard Time`. These are reasonable for the author but surprise other users.

**Required changes:**
- Make UI language, input locale, time zone, and image name overridable via env vars rendered into the unattend template.
- Default to the current values for backward compatibility.
- Validate image name against a small allow-list or document that a mismatch causes Setup to fail.

**Acceptance criteria:**
- Changing locale/edition via env produces a valid unattend without editing XML by hand.
- Defaults preserve current behavior.

### [x] P2.5 Shared folder and virtiofs operational clarity

**Files:** `scripts/create-vm.sh`, `scripts/bootstrap.ps1`, README

Shared dir is optional and reported in preflight, but the guest still needs a mount step. There is no bootstrap action that mounts the virtiofs share or documents the guest-side mount command.

**Required changes:**
- Document the guest mount command for the `winbearable` virtiofs tag.
- Optionally attempt an automatic mount in bootstrap when the tag is present, with a clear status phase.
- If `SHARED_DIR` is set but missing, keep the current explicit “disabled” report (good); do not auto-create host directories.

**Acceptance criteria:**
- Operators can mount the share without reading libvirt XML.
- Bootstrap status records share mount outcome when automation is attempted.

### [x] P2.6 RDP client invocation does not pass the password securely

**Files:** `scripts/vm-connect.sh`

FreeRDP is invoked with user and host only; the password is typed interactively. That is acceptable. Ensure the README does not suggest embedding `DEV_PASSWORD` on the FreeRDP command line.

**Required changes:**
- Confirm docs never recommend `/p:` with the provisioning password.
- Optionally support a `FREERDP_EXTRA_ARGS` passthrough for power users.

**Acceptance criteria:**
- No documented path puts the password on the RDP argv.

### [x] P2.7 Improve doctor output for nested virt readiness

**Files:** `scripts/doctor.sh`

Doctor checks KVM, libvirt, network, OVMF path, disk space, and artifacts. It does not check nested virtualization availability (`kvm_intel nested` / `kvm_amd nested`), swtpm functionality, or whether the default network has DHCP leases available.

**Required changes:**
- Report nested virt module parameter state.
- Report swtpm binary and a trivial capability probe if cheap.
- Note when the default network is active but has no DHCP range configured (rare, but fatal for IP discovery).

**Acceptance criteria:**
- Doctor flags the most common reasons WSL2-inside-guest or guest IP discovery will fail.

---

## P3 — Documentation and polish

### [x] P3.1 Tighten README guarantees to match implementation

**Files:** `README.md`

Review claims about “full Windows 11 compliance”, snapshot “rollbacks”, Windows Update completion, and secret handling. Qualify anything that depends on timing, host state, or Microsoft behavior (MSDM activation, Update success).

**Required changes:**
- Align feature list with actual guarantees.
- Add a short “Limitations” section: internal snapshots, plaintext unattend until cleaned, MSDM not guaranteed to activate, Update best-effort, Fedora-centric host path.
- Link the exact cleanup and wait procedures.

**Acceptance criteria:**
- A skeptical reader can tell what is automated vs. best-effort vs. manual.

### [x] P3.2 Add a minimal troubleshooting section

Cover:
- qemu cannot open ISO under `$HOME` (ACL/SELinux)
- default network inactive
- no guest IP / guest agent not ready
- Secure Boot / OVMF path missing
- Windows Setup disk not found (SATA vs VirtIO boot driver rationale is already in comments; surface it)
- bootstrap lock left behind after a crash

### [x] P3.3 Consistent logging format

Shell scripts use a mix of `log_phase` timestamps and plain echoes. PowerShell uses `Write-Host` plus transcript. Standardize on a small set of prefixes (`[create-vm]`, `[bootstrap]`, etc.) and never log secrets.

### [x] P3.4 LICENSE and third-party notices

MIT is present. Ensure README notes that Windows and VirtIO ISOs are subject to their own licenses and are not redistributed by this repo.

---

# Suggested implementation order

Agents should make small, independently reviewable changes. Do not rewrite the project.

1. **P0.1–P0.2** — Finish secret lifetime documentation/cleanup and SSH key path certainty.
2. **P1.2** — Host-visible bootstrap completion (unblocks reliable snapshot workflow).
3. **P1.1** — Deterministic boot / reduce key-injection race.
4. **P1.4 + P2.1** — XML contract tests and broader script tests.
5. **P1.3** — Bootstrap phase failure semantics.
6. **P1.5–P1.6** — Snapshot safety and ISO permission preflight.
7. **P2.2–P2.7** — Version alignment, portability, locale, share docs, doctor depth.
8. **P3** — README and troubleshooting accuracy.

## Definition of done

Treat the project as ready for trusted personal use when:

- [x] Credential-bearing host artifacts have a clear lifetime and a single cleanup command.
- [x] SSH key installation behavior is verified and reported honestly when keys are absent.
- [x] Operators can wait for bootstrap completion from the host without guessing.
- [x] Domain XML for the supported configuration is asserted by tests.
- [x] Purge, snapshot, and create failure paths remain recoverable and refuse unmanaged disks.
- [x] README limitations match the code.
- [x] `make test` and the security workflow stay green on the supported CI image.

## Out of scope (intentionally)

- Multi-distro host installers beyond the existing `EXTERNAL_HOST_INSTALLER` hook.
- Guaranteed Microsoft activation via MSDM.
- External/backup-grade snapshot storage.
- Full Windows Update success guarantees.
- GUI installer or non-Make front-ends.
- Shipping Windows or VirtIO ISOs inside the repository.
