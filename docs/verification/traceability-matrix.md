# PSAwake — Requirements Traceability Matrix (RTM)

This matrix provides bidirectional V-Model traceability across the [Software Requirements Specification (SRS)](../requirements/srs.md), [Behavioral Specification](../requirements/behavioral-spec.md), [Detailed Design](../architecture/detailed-design.md), and automated verification gates in `tests/powershell/`, `tests/python/`, `Invoke-Build.ps1`, and `.github/workflows/`.

---

## 1. Functional Requirements Traceability (`FR-01` – `FR-11`)

| Req ID | Requirement Summary | Behavioral Spec | Implementation (`PSAwake.psm1` / Tooling) | Verification (Pester / Python / CI) |
|---|---|---|---|---|
| **FR-01.1 – FR-01.2** | Official `kernel32.dll!SetThreadExecutionState` bitmasks (`0x80000000`, `0x01`, `0x02`, `0x40`); no synthetic HID input | §1.1 | `Initialize-AwakeInterop`, `Invoke-Win32SetExecutionState`, `Enter-AwakeState`, `Exit-AwakeState` | `Describe 2` (*Acquires state once*), `Describe 4` (*Keeps outer DisplayOn lock active*), `Describe 12` (*Executes indefinite loop*) |
| **FR-01.3** | Unprivileged `powrprof.dll!CallNtPowerInformation` (`SystemExecutionState = 16`) | §1.2 | `Initialize-AwakeInterop`, `Invoke-Win32GetSystemExecutionState`, `Get-AwakeStatus` | `Describe 10` (*Evaluates ScriptProperties and AliasProperties*), `Describe 12` (*Returns $false for Get-AwakeStatus -Quiet*) |
| **FR-01.4 – FR-01.5** | Non-Windows `PlatformNotSupported` guard & lazy `Add-Type` (never loaded during `-WhatIf`) | §1.4, §3.1, §3.2 | `Initialize-AwakeInterop`, `Start-Awake`, `Invoke-WithAwake` | [PLAT-01](#priority-verification-cases) checks the platform guard; `Describe 1` checks `-WhatIf`. |
| **FR-02.1 – FR-02.3, FR-02.5** | `Duration`, `Until`, and `Process` parameter sets; lock-aware display; cancellation and restoration; output type | §3.1 | `Start-Awake`, `Invoke-AwakeDisplayUpdate`, `Open-AwakeProcessHandle` | `Describe 2`, `Describe 12`, `Describe 18`; [WIN-02](#priority-verification-cases); [background wait cases](../../tests/powershell/PSAwake.Background.Tests.ps1); [interactive Windows checks](test-strategy.md#interactive-windows-wake-lifecycle-check) |
| **FR-02.4** | Acquisition-based elapsed timer vs. resolved wall-clock timer; progress | §3.1 | `Start-Awake`, `Get-AwakeMonotonicTime` | [TIM-01, TIM-02, TIM-05, TIM-06, TIM-07, TIM-08, WIN-01](#priority-verification-cases) |
| **FR-03.1 – FR-03.5** | `Invoke-WithAwake` (`iawake`) `ScriptBlock` & strict `FilePath` (`.ps1`, `.cmd`, `.bat`, `.exe`, `.com`), `-ArgumentList`, pipeline & `$LASTEXITCODE` passthrough | §3.2 | `Invoke-WithAwake`, `Resolve-AwakeFilePath` | `Describe 8` (*Rejects missing files...*, *Executes a valid .ps1*, *Accepts .com files*), `Describe 9` (*Preserves native executable $LASTEXITCODE*) |
| **FR-03.6** | Workload exception propagation isolated from cleanup errors under `ErrorActionPreference = 'Stop'` | §2.3, §6.1 | `Invoke-WithAwake`, `Exit-AwakeState` | [RST-04, RST-05](#priority-verification-cases) |
| **FR-03.7** | Secret redaction in `-WhatIf` and transcripts via `-Name` / safe labels | §3.2 | `Invoke-WithAwake`, `Write-AwakeInfo` | `Describe 1` (*Never echoes raw ScriptBlock secrets into transcript/host output during -WhatIf*) |
| **FR-03.8 – FR-03.10** | Shell activation; same-session and PID-reuse isolation; bounded discovery and picker; handle and wake cleanup | §3.2 | `Invoke-WithAwake`, `Invoke-AwakeLaunchTracking`, `Open-AwakeLaunchProcessHandle` | `Describe 19` (`LCH-01`–`LCH-19`), [worker launch and picker cases](../../tests/powershell/PSAwake.Background.Tests.ps1), [interactive brokered launch checks](test-strategy.md#interactive-brokered-launch-check) |
| **FR-04.1** | Per-thread LIFO stacks (`$script:AwakeStacks`) & ownership enforcement (`CrossThreadAwakeExit`, `InvalidAwakeFrameOwnership`) | §1.3, §2.1, §2.3, §5 | `Get-AwakeThreadStack`, `Enter-AwakeState`, `Exit-AwakeState` | `Describe 12` (*Rejects cross-thread Exit-AwakeState and invalid frame ownership tokens*, *Isolates per-thread wake-lock stacks across concurrent runspaces*) |
| **FR-04.2 – FR-04.3** | Bitwise-OR flag merging (nested & pre-existing external flags) | §2.2, §5 | `Enter-AwakeState` | `Describe 4` (*Keeps outer DisplayOn lock active*), `Describe 12` (*Merges pre-existing non-PSAwake DisplayRequired flags*) |
| **FR-04.4** | Acquisition failure, merge rollback, restore retry and unresolved-state recovery | §2.2, §2.3, §6.1 | `Enter-AwakeState`, `Exit-AwakeState` | Acquisition/merge: `Describe 12` (*Throws terminating error when Enter-AwakeState fails*, *Rolls back to PreviousRawState*); restore: [RST-01, RST-02, RST-03](#priority-verification-cases) |
| **FR-04.5** | Per-thread best-effort restoration on `Module.OnRemove` | §2.4 | `PSAwake.psm1` (`OnRemove` handler), `Get-AwakeThreadStack` | `Describe 12` (*Clears active stack and restores thread state during module OnRemove*) |
| **FR-05.1, FR-05.3, FR-05.5** | Status fields, `$null` OS fallback and output type | §3.3 | `Get-AwakeStatus` | `Describe 10` (properties and output type); [request registry cases](../../tests/powershell/PSAwake.Background.Tests.ps1) for `-Requests` |
| **FR-05.2** | Calling-thread `-Quiet` boolean, including pending recovery | §3.3 | `Get-AwakeStatus` | `Describe 12` (`-Quiet` for an external lock); pending `-Quiet`: [RST-02](#priority-verification-cases) |
| **FR-05.4** | Mode-specific `Remaining`, rounded up and clamped at expiry | §3.3 | `Get-AwakeStatus` | [TIM-04, TIM-05](#priority-verification-cases) |
| **FR-06.1 – FR-06.6** | `-Until` timezone-converted local date anchoring, next-day rollover vs `PastUntilTimestamp`, `InvalidUntilFormat`, `InvalidDstUntilTime`, `>24h` formatting, multi-culture parity | §4.1, §4.2, §6.2, §6.3 | `Resolve-AwakeUntil`, `Format-AwakeDuration` | `Describe 5 & 6`, `Describe 7`, `Describe 13` (all 8 parameterized timezone, midnight, leap-year, ISO-8601, MST DST, and 4-culture suites) |
| **FR-06.7** | Fixed-duration countdowns use elapsed time; `-Until` follows the resolved wall-clock deadline | §3.1, §4.1 | `Start-Awake`, `Get-AwakeMonotonicTime`, `Get-AwakeNow` | [TIM-02, TIM-03, TIM-05, TIM-06, TIM-07, WIN-01](#priority-verification-cases) |
| **FR-07.1 – FR-07.2** | `.Types.ps1xml` (`Active`, `Mode`, `Depth`, `IsAnyAwake`, `IsIndefinite`, `RemainingFormatted`, `PromptBadge`, `Summary`) & `.Format.ps1xml` Table/List views | §3.3 | `PSAwake.Types.ps1xml`, `PSAwake.Format.ps1xml` | `Describe 10` (*Parses as well-formed XML and registers Table and List views for PSAwake.Status*, *PSAwake.Types.ps1xml ETS Computed Members*) |
| **FR-08.1** | Dynamic `Register-ArgumentCompleter` for `-Minutes`, `-Hours`, `-Until`, and `-FilePath` | — | `PSAwake.psm1` (Completer registration block) | `Describe 12` (*Completes -Minutes, -Hours, -Until, and -FilePath parameters via TabExpansion2*) |
| **FR-09.1 – FR-09.2, FR-09.4** | Self-contained installer; payload integrity, encoding, options and isolation | — | `Build-PSAwakeInstaller.ps1` | `Describe 11`, [PKG-01](#priority-verification-cases), and [exact installer acceptance](../../tests/acceptance/PSAwake.Installer.Tests.ps1) on both engines |
| **FR-09.3** | Transactional staging, integrity and rollback | — | `Build-PSAwakeInstaller.ps1` | Payload/staging: `Describe 11` and acceptance; rollback: [INS-01, INS-02](#priority-verification-cases) |
| **FR-10.1** | `Invoke-Build.ps1` pre-gates (`-FixEncoding`, `-Format`) and 4 validation gates (including XML well-formedness), coverage options, and `-PassThru` | — | `Invoke-Build.ps1` | `Describe 15` (sandboxed build gates and coverage threshold); separate `Tagged report fixture` (real NUnit/JaCoCo export) |
| **FR-11.1** | Required CI checks, fresh Pester report retention, and optional post-merge Pester reuse | — | [`.github/workflows/ci.yml`](../../.github/workflows/ci.yml), `PSAwake.BuildSettings.psd1` | PR checks and exact CI installer acceptance on both Windows editions; passing fresh Pester legs upload nonempty NUnit and JaCoCo reports by edition and workflow attempt (`pester-artifacts-<tag>-attempt-<n>`) before recording optional receipts; the Ubuntu `security-fixtures` job runs [the Trivy staging and Bash gate regression fixtures](../../tests/python/test_psawake_security.py) and must pass for `PSAwake Required`; see the [post-merge Pester evidence policy](../governance/contributor-workflow.md#pester-evidence-reuse-on-pushes-to-main) for eligible reuse. |
| **FR-11.2** | Build-once release, ZIP/installer runtime byte parity, package README links, and signing the tested assets’ checksum manifest | — | [`.github/workflows/release.yml`](../../.github/workflows/release.yml), `PSAwake.BuildSettings.psd1` | Rehearsal when required or chosen; fresh NUnit and JaCoCo reports by edition and workflow attempt; exact-asset verification and installer lifecycle checks on both Windows editions (including per-file runtime SHA-256 parity); tag-triggered release with a signed checksum manifest. |

### Priority verification cases

For the platform guard, timing, restore recovery, installer rollback, and native lifecycle checks,
search for the case ID at the start of a Pester `It` title. The adjacent source comment lists the SRS IDs
verified by that case. Keep each ID stable if the title or file changes. This is
lightweight guidance informed by ISO/IEC/IEEE 29148 (testable requirements) and
29119-3 (test results distinct from test definitions), not a conformance claim.
The table specifies expected results; it does not record a test run.

| Requirement(s) | Case ID and test file | Check type | Condition and expected result |
|---|---|---|---|
| FR-01.4 | `PLAT-01` [Pester suite](../../tests/powershell/PSAwake.Runtime.Tests.ps1) | Simulated platform input | Run the real platform guard with an unsupported OS marker. Report `PlatformNotSupported` without calling the Win32 acquisition seam or running the workload. |
| FR-02.4 | `TIM-01` [Pester suite](../../tests/powershell/PSAwake.Runtime.Tests.ps1) | Mocked | With progress enabled, a two-second fixed timer emits a progress update and completion (two `Write-Progress` calls). |
| FR-02.4, FR-06.7 | `TIM-02` [Pester suite](../../tests/powershell/PSAwake.Runtime.Tests.ps1) | Mocked | Step the wall clock backward and then forward. The timer expires after three elapsed seconds and makes exactly one acquire and one restore call. |
| FR-06.7 | `TIM-03` [Pester suite](../../tests/powershell/PSAwake.Runtime.Tests.ps1) | Mocked | Advance elapsed time through a simulated DST fall-back. The one-hour timer completes after two 30-minute ticks. |
| FR-05.4 | `TIM-04` [Pester suite](../../tests/powershell/PSAwake.Runtime.Tests.ps1) | Mocked | With backward and forward wall-clock steps during a three-second fixed timer, `Remaining` is 2, 1, then 0 seconds at the three elapsed ticks. |
| FR-02.4, FR-05.4, FR-06.7 | `TIM-05` [Pester suite](../../tests/powershell/PSAwake.Runtime.Tests.ps1) | Mocked | Resolve an offset-bearing `-Until` to five seconds after the initial UTC time. After fractional, backward, and past-deadline wall-clock steps, `Remaining` rounds up to 5 and 7, then clamps to 0; acquire and restore occur once each. |
| FR-02.4, FR-06.7 | `TIM-06` [Pester suite](../../tests/powershell/PSAwake.Runtime.Tests.ps1) | Mocked | An unlock query crosses the absolute deadline. Restore prior flags without acquiring display. |
| FR-02.4, FR-06.7 | `TIM-07` [Pester suite](../../tests/powershell/PSAwake.Runtime.Tests.ps1) | Mocked | A 250 ms absolute deadline requests a single 250 ms sleep, with and without lock-aware display. Prior flags are restored. |
| FR-02.4 | `TIM-08` [Pester suite](../../tests/powershell/PSAwake.Runtime.Tests.ps1) | Mocked | Progress rendering consumes the remaining fixed duration. Skip sleeping, restore prior flags, and complete progress. |
| FR-02.1, FR-02.3 | `PROC-01` [Pester suite](../../tests/powershell/PSAwake.Runtime.Tests.ps1) | Mocked | The watched process exits during the unlock query. Do not re-enable the display request; restore prior flags and close the handle. |
| FR-04.4 | `RST-01` [Pester suite](../../tests/powershell/PSAwake.Runtime.Tests.ps1) | Mocked | The first native restore returns 0. Retry exactly once with the same flags; on success no frame remains active. |
| FR-04.4, FR-05.2 | `RST-02` [Pester suite](../../tests/powershell/PSAwake.Runtime.Tests.ps1) | Mocked | Both restores return 0. Report `RestoreExecutionStateFailed`, show `Restore pending`, and return true for `-Quiet`. The next same-thread invocation restores the prior flags before acquiring new ones and leaves no tracked state when done. |
| FR-04.4 | `RST-03` [Pester suite](../../tests/powershell/PSAwake.Runtime.Tests.ps1) | Mocked | Inner cleanup fails twice. Status shows `Restore pending` until the outer unwind; the outer restore leaves no active frame. |
| FR-03.6 | `RST-04` [Pester suite](../../tests/powershell/PSAwake.Runtime.Tests.ps1) | Mocked | The workload throws while both cleanup attempts fail under `ErrorActionPreference = 'Stop'`. The caller receives the original terminating message, not the cleanup error. |
| FR-03.6 | `RST-05` [Pester suite](../../tests/powershell/PSAwake.Runtime.Tests.ps1) | Mocked | A terminating workload error with successful cleanup reaches the caller, prior flags are restored, and the frame is inactive. |
| FR-09.1 | `PKG-01` [Pester suite](../../tests/powershell/PSAwake.Tooling.Tests.ps1) | Manifest fixture | Reject duplicate and case-aliased entries, file/directory overlaps, reserved Windows device names, and trailing periods in path components. Do not write an installer. |
| FR-09.3 | `INS-01` [installer acceptance](../../tests/acceptance/PSAwake.Installer.Tests.ps1) | Injected failure; Windows filesystem | Activation rename fails after backup. Report activation failure, restore the prior sentinel and manifest hash at the version path, and leave neither staging nor backup directories. |
| FR-09.3 | `INS-02` [installer acceptance](../../tests/acceptance/PSAwake.Installer.Tests.ps1) | Injected failures; Windows filesystem | Activation and backup restoration renames fail. Report both errors and the retained backup path; preserve the original sentinel in that backup, with no activated version or staging directory. |
| FR-09.3 | `INS-03` [installer acceptance](../../tests/acceptance/PSAwake.Installer.Tests.ps1) | Windows filesystem | A failed Desktop profile write leaves both module editions and the Core profile installed. Removing the obstruction permits a retry. |
| FR-09.3 | `INS-04` [installer acceptance](../../tests/acceptance/PSAwake.Installer.Tests.ps1) | Native Windows | Installation inside `Invoke-WithAwake` stages the new files without unloading the owner; the outer workload retains its frame until cleanup. |
| FR-09.2 | `INS-05` [installer acceptance](../../tests/acceptance/PSAwake.Installer.Tests.ps1) | Windows filesystem | A locked Desktop profile does not stop uninstall from removing both module trees and cleaning the Core profile. The Desktop profile is unchanged and can be cleaned by a retry. |
| FR-09.2 | `INS-06` [installer acceptance](../../tests/acceptance/PSAwake.Installer.Tests.ps1) | Native Windows | Uninstall from an active workload leaves the module, profile, and wake frame in place; a retry removes the module and badge after normal cleanup. |
| FR-09.2 | `INS-07` [installer acceptance](../../tests/acceptance/PSAwake.Installer.Tests.ps1) | Windows filesystem and PowerShell parser | Preserve the original profile without writing a backup if the profile already has parse errors or removing the badge would introduce them. Report the skip without undoing the module installation or uninstall. |
| FR-02.4, FR-06.7 (unadjusted timeout only) | `WIN-01` [installer acceptance](../../tests/acceptance/PSAwake.Installer.Tests.ps1) | Native Windows | From the exact installed payload, probe real Win32 thread flags: scoped work restores the seeded flags; a one-second timer does not return before 900 ms, restores the flags, and leaves no tracked state. |
| FR-02.1, FR-02.3 | `WIN-02` [installer acceptance](../../tests/acceptance/PSAwake.Installer.Tests.ps1) | Native Windows | A disposable child is signaled only after the exact installed module acquires real wake flags. Its exit ends the request, restores the seeded flags, and leaves no tracked state. |

**Limits:** Fixed-duration clock-step cases simulate the clocks; they do not
change a real Windows system clock. `TIM-04` checks whole-second samples, not
fractional rounding for fixed durations. `TIM-07` checks the requested sleep,
not Windows timer precision. `RST-04` proves the original message wins, not
identity of every field in the error record. Installer rollback
assertions verify the listed recovery files and diagnostics, not every payload
file. Keep interactive Ctrl+C, session lock, process lifetime, and console
`-Confirm` observations separate; see the [test strategy](test-strategy.md#interactive-windows-wake-lifecycle-check)
and [release evidence](../governance/release-process.md#record-release-evidence).

The [shared security gate](../architecture/system-architecture.md#security-gates-and-action-updates) contributes independent required evidence to `FR-11` on the CI candidate and on the exact release event SHA. Pinact age is advisory. The scan gate cannot replace installer or package verification.

---

### Background and shared-worker verification

These entries map the background request behavior to its test evidence. They describe the checks, not their results.

| Requirement(s) and behavior | Automated check | Interactive check |
|---|---|---|
| **FR-02.6, FR-03.11**: Detached request startup, timing, and cleanup | [Background suite](../../tests/powershell/PSAwake.Background.Tests.ps1): dispatch with substituted dependencies, absolute deadline, lock-aware display updates, PID reuse rejection, and publication failure. [Status suite](../../tests/powershell/PSAwake.Status.Tests.ps1): real timer expiry and independent requests for one process; the background suite also exercises a real rejected startup. | [Close the originating terminal after acquisition](test-strategy.md#shared-windows-app-worker-and-detached-requests-interactive-windows) and observe the request from a new terminal. |
| **FR-05.6, FR-05.7**: Request status and cancellation | [Background suite](../../tests/powershell/PSAwake.Background.Tests.ps1): reject stale or malformed records, refresh target snapshots, reject unknown or foreground IDs, and exercise `-Select` input and `-WhatIf`. [Status suite](../../tests/powershell/PSAwake.Status.Tests.ps1): stopping one background request leaves the other request and its target process running. | [Stop one request during live Windows App use](test-strategy.md#shared-windows-app-worker-and-detached-requests-interactive-windows) and verify the other request and both desktops stay open. |
| **FR-03.9–FR-03.11**: Shared Windows App worker | [Runtime suite](../../tests/powershell/PSAwake.Runtime.Tests.ps1): `LCH-15`–`LCH-19` cover existing-process reuse, transient processes, ambiguity, gate release, and worker dispatch. [Background suite](../../tests/powershell/PSAwake.Background.Tests.ps1): verify the selected process is published without a picker. | [Exercise two desktops in both launch orders and with nearly simultaneous launches](test-strategy.md#shared-windows-app-worker-and-detached-requests-interactive-windows); confirm PID reuse on that Windows App build. |

## 2. Non-Functional Requirements Traceability (`NFR-01` – `NFR-08`)

| Req ID | Category | Implementation Mechanism | Verification Gate |
|---|---|---|---|
| **NFR-01** | Desktop 5.1 & Core 7+ Parity | `#Requires -Version 5.1`, `CompatiblePSEditions = @('Desktop', 'Core')`, PS 5.1-compatible syntax, UTF-8 BOM installed files | `ci.yml` & `release.yml` matrix (`pwsh` + `powershell`), `PSUseCompatibleSyntax` rule, `Describe 11` |
| **NFR-02** | Zero Runtime Dependencies | Inline C# P/Invoke in `PSAwake.psm1`, built-in .NET types only | `PSAwake.psd1` (`RequiredModules` unset), `Describe 10`, `Describe 11` |
| **NFR-03** | Least Privilege | Unprivileged `SetThreadExecutionState` & `CallNtPowerInformation`, `-Scope CurrentUser` default | `Describe 4`, `Describe 10`, `Describe 11`; [standard-user Windows check](test-strategy.md#interactive-windows-wake-lifecycle-check). Workflow success alone does not establish the runner account's privilege level. |
| **NFR-04** | Security & Privacy | Safe `-Name` labels for PSAwake messages, payload hashes, and verified bootstrap | `Describe 1` (module-generated preview output), `Describe 11` (payload SHA-256), `Describe 16` (bootstrap with injected verifier and download results), `PSAvoidUsingInvokeExpression` rule |
| **NFR-05** | Shared Test Coverage Floor | Shared threshold and coverage targets in `PSAwake.BuildSettings.psd1` | `Invoke-Build.ps1 -Coverage`, both CI and release Windows matrices, `Describe 15` |
| **NFR-06** | Static Analysis (0 Warnings) | 46 rules configured in `PSScriptAnalyzerSettings.psd1` | `Invoke-Build.ps1` Gate 2, `ci.yml` (`lint`), `release.yml` (`verify`); `Describe 17` covers the separate read-only staged-formatting helper |
| **NFR-07** | Manifest Hygiene | Explicit `FunctionsToExport` (4) and `AliasesToExport` (4), zero `*` wildcards | `Describe 10` (*Passes Test-ModuleManifest with expected metadata and zero wildcard exports*), `PSUseToExportFieldsInManifest` |
| **NFR-08** | Stream Discipline | `Write-AwakeInfo` / `Write-Information` (Stream 6), `-Quiet` switch, zero `Write-Host` in module/build scripts | `Describe 9` (*Suppresses stream 6 Information records*), `PSAvoidUsingWriteHost` rule |
