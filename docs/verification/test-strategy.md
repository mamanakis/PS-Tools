# PSAwake — Verification & Test Strategy

This document defines the verification architecture, mock isolation model, static analysis policy, dual-edition CI matrix, and code coverage enforcement used to verify **PSAwake** against the [Software Requirements Specification](../requirements/srs.md) and [Behavioral Specification](../requirements/behavioral-spec.md).

---

## 1. Verification Objectives & Principles

1. **Test Isolation:** Use temporary Documents and profile paths for installer tests, and mock Windows power calls in unit-level behavioral tests. The separate native release acceptance test intentionally sets and restores the runner thread’s real Win32 execution state. Run it in a disposable Windows runner process.
2. **Deterministic Clock & Timezone Testing:** Unit tests use injectable clocks and explicit timezones rather than real sleeps or the runner's locale. The native release acceptance test intentionally exercises a real timeout.
3. **Dual-Edition Engine Parity (`NFR-01`):** The Pester matrix and exact-artifact release verification cover **PowerShell 7 (`Core`)** and **Windows PowerShell 5.1 (`Desktop`)**. Static checks run separately. See [support and verification scope](../README.md#support-and-verification-scope) for the limits of that evidence.
4. **Quality gates:** CI separates format, manifest/XML well-formedness, and static analysis from Pester/coverage and installer smoke testing. CI runs the exact generated installer on both editions after packaging. Release verification additionally tests the release ZIP and reruns acceptance against the release installer. The shared [build settings](../../PSAwake.BuildSettings.psd1) define the coverage floor.

---

## 2. Test Levels & Scope

| Level | Target Artifacts | Mechanism | Gate Owner |
|---|---|---|---|
| **Static Verification** | Manifest, type and format XML, and configured PowerShell targets | `Invoke-Formatter`, `Test-ModuleManifest`, `[xml]` parsing for well-formedness (not schema validation), and `PSScriptAnalyzer`. Pester separately verifies type and format registration and rendering. | `Invoke-Build.ps1` Gates 1–2, `ci.yml` (`lint`), `release.yml` (`verify`) |
| **Unit & Mocked Behavioral Tests** | `PSAwake.psm1` (runtime and agent export), ETS `.Types.ps1xml`, `.Format.ps1xml` | Pinned Pester ([runtime](../../tests/powershell/PSAwake.Runtime.Tests.ps1), [status](../../tests/powershell/PSAwake.Status.Tests.ps1), and [tooling](../../tests/powershell/PSAwake.Tooling.Tests.ps1) suites; `Describe` 1–10, 12–14, 18–19) using module mock seams and `InModuleScope` | `Invoke-Build.ps1` Gate 3, `ci.yml` (`test`), `release.yml` (`verify`) |
| **Background Request & Launch Picker Tests** | `PSAwake.psm1` | The [background suite](../../tests/powershell/PSAwake.Background.Tests.ps1) runs worker logic in the Pester session with substituted Win32, launch, clock, and console inputs and a disposable request registry. Cases cover startup validation, timer and process waits, PID reuse, request snapshots, cancellation, and picker selection. | `Invoke-Build.ps1` Gate 3, `ci.yml` (`test`), `release.yml` (`verify`) |
| **Native Background Integration** | `PSAwake.psm1`, detached `PSAwake.Worker.ps1` | On Windows, the [status suite](../../tests/powershell/PSAwake.Status.Tests.ps1) starts real workers to check timer expiry and independent requests for one process. The [background suite](../../tests/powershell/PSAwake.Background.Tests.ps1) also checks propagation of a real worker's failed startup acknowledgement. Closing the originating terminal and testing live Windows App handoff remain [interactive checks](#shared-windows-app-worker-and-detached-requests-interactive-windows). | `Invoke-Build.ps1` Gate 3, `ci.yml` (`test`), `release.yml` (`verify`) |
| **Sandboxed Packaging & Build Integration** | `Build-PSAwakeInstaller.ps1`, generated `Install-PSAwake.ps1`, `Invoke-Build.ps1` | Pester `$TestDrive` sandboxes (`Describe` 11 and 15, and the separate tagged-report fixture) testing compilation, SHA-256/BOM checks, `-WhatIf`, `-AddPromptBadge`, `-NoImport`, `-Uninstall`, local dot-sourced scriptblock scope isolation, relative build output paths, and build-gate orchestration including tagged NUnit/JaCoCo reports | `Invoke-Build.ps1` Gates 3–4, `ci.yml` (`test`, `package`) |
| **Bootstrap & Staged-Formatting Integration** | `Install-PSAwakeVerified.ps1`, `tools/Test-PSAwakeStagedFormatting.ps1` | `Describe` 16 substitutes network and Cosign results to test fail-closed verification; `Describe` 17 checks that the Git index and worktree are unchanged. | `Invoke-Build.ps1` Gate 3, `ci.yml` (`test`), `release.yml` (`verify`) |
| **Repository Tool Fixtures** | [`test_psawake_tools.py`](../../tests/python/test_psawake_tools.py) | Python `unittest` exercises Markdown and workflow checks, Pester evidence behavior, staged workflow validation, and reviewed contributor actions with offline fixtures. Git/PowerShell integration requires Windows and both PowerShell editions. | `ci.yml` (`lint`); see [Repository Tools](../governance/repository-tools.md) |
| **Security Regression Fixtures** | [`test_psawake_security.py`](../../tests/python/test_psawake_security.py) | Offline Python `unittest` verifies Trivy report handling, committed-source staging, and Bash gate behavior. POSIX-only cases execute on Ubuntu; Windows product and contributor-tool tests still run on Windows. | `ci.yml` (`security-fixtures` → `PSAwake Required`) |
| **Release & Artifact Smoke Tests** | `Install-PSAwake.ps1`, `PSAwake-<tag>.zip`, `SHA256SUMS.txt` | Download by build artifact ID and hard-fail on hash mismatch. On each Windows engine, preview and stage the installer, compare each runtime file's SHA-256 to its counterpart in the ZIP, then import both copies. The separate [`PSAwake.Installer.Tests.ps1`](../../tests/acceptance/PSAwake.Installer.Tests.ps1) container also runs lifecycle tests (with injected activation and rollback and profile failures, consent decisions, and deferred import), byte-exact profile round trips and backups on both engines, and native Win32 acquisition and restoration tests for timed and process-bound runs. Actual console `-Confirm` prompts still need manual coverage. CI and release use the same acceptance runner and retain their NUnit reports; publish rechecks the same release bytes before signing. | `release.yml` (`build` → `verify` → `publish`) |


The [priority verification cases](traceability-matrix.md#priority-verification-cases)
list the condition, expected result, and check type. Record actual results
separately:

| Evidence | Record |
|---|---|
| **Fresh automated** | Link the current run/job and report or give the local command and result. Identify the tested commit, engine, and any failed, skipped, or not-run checks. See the fresh CI jobs for the NUnit and JaCoCo artifacts. |
| **Reused CI** | For an eligible post-merge reuse, label the Pester leg as reused, not rerun. Link the original fresh job from the current run summary. A report-only `Would reuse` still runs Pester. This evidence cannot replace release verification. |
| **Manual** | Record the check, tested commit or exact package hash, Windows build, engine, and observed result (pass, fail, or outstanding with reason). A checklist or a mocked test does not demonstrate the manual outcome. |

A [release rehearsal](../governance/release-process.md#rehearse-without-publishing)
is manually triggered but produces fresh automated evidence in both Windows
legs without signing or publishing. Follow the
[release evidence checklist](../governance/release-process.md#record-release-evidence)
for the tested commit, exact hashes, edition results and manual observations.
To exercise the failure gate on a test branch, modify a downloaded copy of
either asset before its hash-check step; the run should fail without reaching
publish.

---

## 3. Mock Seam & Isolation Architecture

Because Pester cannot mock static .NET methods (`[AwakeInteropV3.PowerManagement]::SetThreadExecutionState` or `[datetimeoffset]::Now`), `PSAwake.psm1` exposes thin private PowerShell functions specifically for Pester interception (detailed in [Detailed Design](../architecture/detailed-design.md)):

| Mock Seam / Injection Point | Verified Behaviors |
|---|---|
| `Initialize-AwakeInterop` | Proves `-WhatIf` performs zero native C# `Add-Type` compilation. |
| `Invoke-Win32SetExecutionState` | Records exact `uint32` flag call sequences (`0x80000001`, `0x80000003`, `0x80000000`), simulates external pre-existing thread locks (`0x80000002`), and injects `[uint32]0` return codes for acquisition, merge rollback, and cleanup error isolation. |
| `Invoke-Win32GetSystemExecutionState` | Simulates OS-wide wake bitmasks and `$null` fallback paths without depending on other processes running on the test host. |
| `Get-AwakeNow`, `Get-AwakeMonotonicTime`, and `Start-Sleep` | Advance wall time and elapsed time independently to verify that fixed durations survive clock steps while `-Until` tracks its absolute deadline. |
| `Resolve-AwakeUntil -Now -TimeZone` | Tests UTC-7, UTC+0, UTC+5:30, UTC+14, cross-date UTC/MST boundaries, leap years, and `Mountain Standard Time` spring-forward gaps deterministically. |
| `$TestDrive\SandboxRepo` and mocked `Invoke-Pester` | Exercises build-gate decisions without re-entering Pester or disrupting the outer collector. The tagged-report fixture runs real Pester in a separate workspace and fresh same-edition process to verify NUnit and JaCoCo exports. |
| Multi-Runspace Thread Synchronization | Uses `[runspacefactory]::CreateRunspace()` and `ManualResetEventSlim` barriers in `Describe 12` to verify per-thread stack isolation when concurrent runspaces exit out of global LIFO order. |

---

## 4. Code Coverage Policy (`NFR-05`)

- **Minimum threshold and targets:** [`PSAwake.BuildSettings.psd1`](../../PSAwake.BuildSettings.psd1) defines `MinCoverage`, `CoverageTargets`, and the Pester version. CI and release use the shared **85%** threshold. Local `Invoke-Build.ps1 -Coverage` uses it by default; `-MinCoverage` can override it for a local run.
- **Reports:** JaCoCo XML is written to `coverage-local.xml` by default and to `coverage-pwsh7.xml` or `coverage-winps51.xml` for a fresh CI run. Code coverage is separate from the requirement-to-test mapping.
- **Instrumentation boundary:** `CoverageTargets` measures `PSAwake.psm1`, `Build-PSAwakeInstaller.ps1`, and `Invoke-Build.ps1`. The [background suite](../../tests/powershell/PSAwake.Background.Tests.ps1) exercises the worker dispatcher and request lifecycle in the instrumented Pester session. A native child-process test can verify the worker's behavior, but commands executed only inside that child are not counted in the parent's coverage report. `PSAwake.Worker.ps1` is not a coverage target.
- **Missed commands and evidence:** Use `-Coverage -ShowMissed` to identify gaps in the current run instead of assuming only interop or platform guards are uncovered. Record the measured percentage, tested commit, and report for each fresh Windows PowerShell 5.1 and PowerShell 7 run. Record interactive results separately; the automated coverage percentage does not establish terminal-close survival or live Windows App handoff.

---

## 5. Running Verification Locally

The build selects only the contributor suites listed in `TestTargets` in
`PSAwake.BuildSettings.psd1`. Do not run Pester discovery across `tests/`: the
release acceptance suite requires an explicit container
with the exact installer and its metadata. See [local acceptance instructions](../governance/repository-tools.md#run-installer-acceptance-locally).
Run the repository tool fixtures with `python -B -m unittest discover -s tests/python`.

```powershell
# Run all 4 gates (Manifest/XML, PSScriptAnalyzer, Pester, Offline Installer)
.\Invoke-Build.ps1

# Auto-normalize encodings and formatting before running gates
.\Invoke-Build.ps1 -FixEncoding -Format

# Enforce the shared coverage floor and inspect uncovered commands
.\Invoke-Build.ps1 -Coverage -ShowMissed -Verbosity Normal

# Exercise tagged NUnit/JaCoCo output as CI does
.\Invoke-Build.ps1 -InstallTools -SkipStatic -SkipPackage -Coverage -ReportTag local-ci -Verbosity Normal
```

---

## 6. Security Workflow Verification

Trivy, zizmor, and Pinact run alongside the Windows matrix. The aggregate check fails on required scan failures, skipped/cancelled results, and missing evidence. Pinact age is advisory. Trivy reports only an aggregate secret-finding count; it is not a substitute for PowerShell analysis or installer testing. CI also requires the Ubuntu `security-fixtures` job; those fixtures test the Linux CI tooling, not PSAwake runtime support.

Verify a clean PR and run a no-publish rehearsal. Check that both use the same revision for security and Windows verification. Use [offline report and gate fixtures](../../tests/python/test_psawake_security.py) for malformed reports, nonzero findings, missing/skipped jobs, and minimum-age failures; no real credential is needed. To run the complete fixture file on Linux, use `python3 -B -m unittest discover -s tests/python -p 'test_psawake_security.py' -v` from the repository root. On an isolated test branch verify that a controlled gate failure turns `PSAwake Required` red and that Windows results still report. If a merge queue is enabled verify `merge_group` also reports the check. Follow the [branch rule rollout](../governance/release-process.md#4-security-gates-and-action-update-review) before replacing existing requirements.

---

## Related Documents

- [Requirements Traceability Matrix (RTM)](traceability-matrix.md)
- [Detailed Design & Testability Rationale](../architecture/detailed-design.md)
- [Coding Standards](../governance/coding-standards.md)

## Interactive Windows wake lifecycle check

Run from a standard (non-administrator) user account on a disposable Windows workstation or interactive VM in **Windows PowerShell 5.1** and **PowerShell 7** (`-NoProfile`). Before the wake lifecycle checks, verify the exact installer hash and confirm `-Scope CurrentUser -NoImport` succeeds with a temporary `-DocumentsRoot`; record the account privilege level and result separately from CI. The release test already exercises real Win32 acquisition and prior-state restoration after a one-second timeout without requiring an interactive desktop. It also checks restoration after a disposable child exits. Use a real console for the cancellation check below; exiting the entire owner process is not equivalent to releasing the request in a live shell.

1. Open an **owner** console and a separate **observer** console. Import the same patched manifest in both (`Import-Module .\PSAwake.psd1`). Close other apps holding wake requests or use a clean VM. From the observer, capture `powercfg /query` and the baseline display/system request flags with `Get-AwakeStatus | Select-Object OSSystemRequired, OSDisplayRequired`. Expect both flags to be false before testing. If they are not, isolate the environment or use `powercfg /requests` from an elevated observer to identify the requester.
2. On the owner, run `Start-Awake -Seconds 20 -DisplayOn`. Check the observer sees both flags become true, then both return to baseline after expiry. Confirm `Get-AwakeStatus -Quiet` on the same owner returns false.
3. In the same owner console, run `Start-Awake -DisplayOn`, confirm both flags become true, and press **Ctrl+C** once. Keep the owner shell open. Verify it responds to commands, `Get-AwakeStatus -Quiet` is false, and both observer flags return to baseline. Repeat with a timed run while progress is visible.
4. Run `Start-Awake -Minutes 2 -DisplayOn -AllowDisplayOffWhileLocked`. Lock the owner’s Windows session; verify the system flag remains set and the display flag clears, then unlock and verify the display flag returns. On a single desktop where an observer cannot be used while locked, sample the two flags periodically in the observer and review the samples after unlock. Repeat with a timer short enough to expire while locked; unlocking must not recreate the request. Use flags, not whether the monitor visibly turns off.
5. Start a disposable ordinary process (for example Notepad) and run `Start-Awake -ProcessId <target PID>`. Verify the system flag clears after manually closing the target. Repeat, pressing Ctrl+C instead: the request must clear and the target must remain running. Do not use an unrelated process as the fixture.
6. Capture `powercfg /query` again and compare with the original output: the active plan and settings should be unchanged. Record the Windows build, PowerShell edition/version, console host, and results. If available, repeat on AC and battery and record what the OS actually honors rather than assuming a set request overrides explicit sleep or device policy.

## Interactive brokered launch check

Run on both PowerShell editions, in a real standard-user console, using authorized disposable targets. Record Windows/App build, session scope, picker backend, and observed wake flags. This check is separate from CI.

1. Exercise `.lnk`, `.url`, `.appref-ms`, a registered test URI, and a detached `.exe` launcher; include one launcher that needs `-LaunchArguments`. A bad association must fail with no active frame left. Check `Get-Help Invoke-WithAwake -Full` and `Get-Help about_PSAwake` against the shipped syntax.
2. For Windows App, run `iawake -LaunchTarget '.\Cloud PC.lnk' -ProcessNameRegex '^msrdc$' -PickerMode Auto` on the **local** PC. Test cold start, already-running App, and two concurrent connections from separate local terminals. Disconnect one while leaving the other and Windows App open. Note whether `msrdc` exits, lingers, or is shared; do not record a disconnect guarantee for a reused or persistent worker. Try reconnect, a slow sign-in and an unrelated same-session process start.
3. Verify picker multi-select, rescan and cancellation with and without `Out-GridView` installed. In a redirected or `-NonInteractive` process verify no picker is shown. Stop with Ctrl+C during discovery and steady-state waiting; the app must remain open and that invocation's wake request must clear.
4. On a representative multi-session host, if available, measure discovery CPU time and handle count for the caller with at least 26 other active sessions. Check that no other session appears in the picker or is held after the local worker exits. Record if this environment was unavailable; the mocked case is not a load test.

## Post-merge Pester evidence checks

The [CI evidence policy](../governance/contributor-workflow.md#pester-evidence-reuse-on-pushes-to-main) is report-only until enabled by the maintainer. Offline fixtures check exact matches, pre-merge recording, signer restrictions, run attempts, successful fresh steps, receipt ZIP integrity, and the opt-in. These fixtures do not verify live signatures. The Windows CI lint job also tests the local helper on both PowerShell editions using a disposable Git repository. Review live `main` run summaries before enabling reuse; a PR or manual CI run should always execute both Pester legs. Rehearsals and tag-triggered release runs always verify their own artifacts.

### Shared Windows App worker and detached requests (interactive Windows)

Run on the local Windows client in Windows PowerShell 5.1 and PowerShell 7. Use two different approved shortcuts and the launcher examples in the [user guide](../operations/user-guide.md#24-run-two-windows-app-desktops-and-keep-awake-after-closing-powershell).

1. Cold-start each shortcut by itself, then launch both in either order and nearly simultaneously from two terminals. No picker should appear. Check that each foreground terminal prints the actual tracked name/PID, and that the ephemeral second launcher is not mistaken for the surviving worker.
2. Repeat with `-Background`. After both requests are returned, close the originating terminals. From a new terminal confirm two request IDs and, when Windows App reuses its worker, the same `msrdc` PID on both. The display/system flags should match the remaining requests. OS-wide flags may also reflect unrelated software.
3. Stop one request by ID. Verify the other remains and neither remote desktop closes. Close one desktop, then the other. If `msrdc` remains running, status should still show the request; it is a process wait, not a desktop disconnect detector. Use `Stop-Awake -Select` to release it if necessary.
4. Start a short `awake -Seconds 15 -DisplayOn -Background` timer and close the terminal after the request is returned. Verify it stays active until its deadline and disappears afterward. Also verify `-WhatIf` starts neither a worker nor an application.
