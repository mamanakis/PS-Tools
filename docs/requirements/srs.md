# PSAwake — Software Requirements Specification

**Applicability:** This specification describes the source at this revision. For a released version, use the documentation at its release tag. See the [module manifest](../../PSAwake.psd1) for version, identity, and declared PowerShell compatibility, and the [support and verification scope](../README.md#support-and-verification-scope) for the distinction between supported and tested configurations.

---

## 1. Purpose & Scope

`PSAwake` is a PowerShell keep-alive utility for Windows with inline C# interop and no external module runtime dependencies. It requests that Windows defer idle sleep and display timeout without requiring Administrator privileges for normal module use. Windows policies and explicit sleep requests remain in effect.

This specification defines the functional, non-functional, interface, packaging, and verification requirements implemented across the repository so that an independent agent or engineer can reproduce an equivalent codebase. See also the [Behavioral Specification](behavioral-spec.md) and [Requirements Traceability Matrix](../verification/traceability-matrix.md).

---

## 2. Functional Requirements

### FR-01: Official Win32 Power Management Interop
- **FR-01.1:** The module MUST use `kernel32.dll!SetThreadExecutionState` to acquire and restore thread execution states using `[Flags] uint` values:
  - `ES_CONTINUOUS = 0x80000000` (`2147483648`)
  - `ES_SYSTEM_REQUIRED = 0x00000001` (`1`)
  - `ES_DISPLAY_REQUIRED = 0x00000002` (`2`)
  - `ES_AWAYMODE_REQUIRED = 0x00000040` (`64`)
- **FR-01.2:** The module MUST NOT use synthetic input mechanisms (`SendKeys`, mouse jigglers, or UI automation).
- **FR-01.3:** The module MUST use `powrprof.dll!CallNtPowerInformation` (`InformationLevel = 16 / SystemExecutionState`) to query OS-wide execution state without requiring Administrator elevation.
- **FR-01.4:** On non-Windows operating systems (`$env:OS -ne 'Windows_NT'`), native interop initialization MUST throw a terminating `PlatformNotSupportedException` with `FullyQualifiedErrorId = 'PlatformNotSupported'`.
- **FR-01.5:** Native C# interop types (`AwakeInteropV3.PowerManagement`) MUST be loaded lazily via `Add-Type` only when an actual power state operation or status query executes—never during `-WhatIf` dry runs.

### FR-02: Timed & Indefinite Keep-Alive (`Start-Awake` / Alias `awake`)
- **FR-02.1:** `Start-Awake` MUST support three parameter sets:
  - `Duration` (default): `-Hours [int]`, `-Minutes [int]` (Position 0), `-Seconds [int]`. If all three are 0 or omitted, the command runs indefinitely until interrupted (`Ctrl+C`).
  - `Until`: `-Until [string]` (Mandatory), specifying a target clock time or full timestamp.
  - `Process`: `-ProcessId [int]` (Mandatory), binding to one existing local process until exit or cancellation. It MUST wait on a retained handle and MUST NOT terminate the target.
- **FR-02.2:** Common parameters: `-DisplayOn`, `-AllowDisplayOffWhileLocked` (requires `-DisplayOn`), `-NoProgress`, `-Quiet`, `-Background`, and optional `-Name` for a status label, plus standard `-WhatIf`/`-Confirm` via `SupportsShouldProcess = $true`.
- **FR-02.3:** `Start-Awake` MUST acquire the Win32 execution state before entering its wait loop and MUST attempt to restore the prior state in a `finally` block before progress cleanup. If restoration fails, apply `FR-04.4`. Lock-aware runs MAY change the display request on the owning thread only when the effective mask changes, preserving inherited flags and the system request.
- **FR-02.4:** Fixed durations MUST use elapsed time starting at acquisition; `-Until` MUST use its resolved wall-clock instant. Timed waits MUST cap each requested sleep to the remaining time, rounded up to the next millisecond; actual wake-up depends on host scheduling. Timed foreground runs MUST render progress unless disabled. The detached worker MUST not render progress.
- **FR-02.5:** `Start-Awake` MUST emit no pipeline objects in foreground mode and return a `PSAwake.Request` snapshot after background acquisition.
- **FR-02.6:** `Start-Awake -Background` MUST support durations, including indefinite waits, resolved `-Until` deadlines, and process waits. A detached same-edition worker MUST own the request independently of the initiating console after acquisition; no worker starts on `-WhatIf`. This does not guarantee persistence across logoff, restart, or a host policy that terminates child processes.

### FR-03: Scoped Workload Execution (`Invoke-WithAwake` / Alias `iawake`)
- **FR-03.1:** `Invoke-WithAwake` MUST support three parameter sets:
  - `ScriptBlock` (default): `-ScriptBlock [scriptblock]` (Mandatory, Position 0).
  - `FilePath`: `-FilePath [string]` (Mandatory).
  - `LaunchTarget`: Mandatory literal `.lnk`, `.url`, `.appref-ms`, `.exe`, or absolute non-file URI; optional native arguments for `.exe` only.
- **FR-03.2:** Common parameters: `-Name [string]`, `-DisplayOn`, `-Quiet`, plus `SupportsShouldProcess = $true`. `-ArgumentList [object[]]` applies to the direct `ScriptBlock` and `FilePath` sets only.
- **FR-03.3:** `-FilePath` MUST strictly validate that:
  1. The path exists (throws `*Cannot find*` otherwise).
  2. The path is not a directory (throws `*directory*` otherwise).
  3. The file extension is an allowed executable/script type (`.ps1`, `.cmd`, `.bat`, `.exe`, `.com`; throws `*Unsupported file extension*` otherwise).
- **FR-03.4:** `Invoke-WithAwake` MUST pass `-ArgumentList` (including a single false-valued argument) to the invoked `ScriptBlock` or script/executable and return all pipeline output unmodified (`[OutputType([psobject])]`).
- **FR-03.5:** Native executable exit codes (`$LASTEXITCODE`) MUST be preserved without assigning to automatic variables.
- **FR-03.6:** Terminating exceptions thrown by the workload MUST propagate unchanged to the caller. Even if state restoration fails under `$ErrorActionPreference = 'Stop'`, the cleanup failure MUST NOT mask the primary workload exception.
- **FR-03.7:** During `-WhatIf` and stream-6 logging, `Invoke-WithAwake` MUST use `-Name` (or filename for `-FilePath`, or a generic label) and MUST NOT echo raw `ScriptBlock` source in PSAwake-generated messages. This requirement does not cover the caller's input or workload output captured by other logging.
- **FR-03.8:** Launch mode MUST validate targets and regex before activation, hold an independent wake frame through discovery and waiting, and use generic launch labels without echoing raw URIs or native arguments in module-generated diagnostics. `-WhatIf` MUST NOT enumerate, launch, prompt in the picker, or acquire a frame.
- **FR-03.9:** Launch discovery MUST be bounded by a monotonic window, filter strictly to the calling Windows session, and prefer a unique live new regex match for automatic binding. With `-ReuseExistingProcess` and an explicit regex it MAY use a single verified baseline match when no viable new match remains. Ambiguous matches MUST NOT be resolved automatically. The optional picker MUST support explicit multi-selection, existing processes, rescan and cancellation, and MUST NOT prompt in unattended or unsupported console contexts.
- **FR-03.10:** Launch tracking MUST revalidate session and `(PID, start time)` around handle acquisition and wait only on retained handles. Cleanup MUST dispose handles and restore the invocation frame on completion, cancellation, or failure without terminating target processes. Tracking does not promise connection-state detection.
- **FR-03.11:** `Invoke-WithAwake -LaunchTarget -Background` MUST use `-PickerMode Never` and return a `PSAwake.Request` only after the detached worker acquires wake state and attaches to a live target. Foreground launch tracking MUST report matched names and PIDs on stream 6 unless suppressed. Independent requests MAY track the same process without releasing one another.

### FR-04: Composable & Thread-Safe State Stack
- **FR-04.1:** Active wake locks MUST be tracked on per-thread LIFO stacks keyed by `CurrentManagedThreadId` (`$script:AwakeStacks`), enforcing thread and frame-token ownership in `Exit-AwakeState` (`CrossThreadAwakeExit` / `InvalidAwakeFrameOwnership`).
- **FR-04.2:** Nested calls on the same thread (e.g., `Invoke-WithAwake` inside `Invoke-WithAwake -DisplayOn`) MUST merge flags via bitwise OR so an inner System-only lock NEVER downgrades an outer `DisplayRequired` lock.
- **FR-04.3:** When the current thread's stack is empty and a pre-existing non-PSAwake thread execution state (e.g., `ES_CONTINUOUS | ES_DISPLAY_REQUIRED = 0x80000002`) is returned by `SetThreadExecutionState`, `Enter-AwakeState` MUST detect and re-apply the merged flags (`0x80000003`) while saving the original `PreviousRawState` (`0x80000002`) for restoration on exit.
- **FR-04.4:** If `SetThreadExecutionState` returns `0` during acquisition, merge, or restoration:
  - Acquisition failure throws terminating error (`SetExecutionStateFailed`).
  - Merge failure attempts best-effort rollback to `PreviousRawState` before throwing terminating error (`MergeExecutionStateFailed`). If rollback fails, retain a pending frame for recovery before a subsequent same-thread acquisition.
  - Restoration retries once on the initiating thread. If both attempts fail, retain recovery state, report `RestoreExecutionStateFailed` without masking workload errors, and allow a subsequent same-thread invocation or outer unwind to recover.
- **FR-04.5:** Module unload (`$MyInvocation.MyCommand.ScriptBlock.Module.OnRemove`) MUST perform best-effort restoration of the executing thread's baseline state and remove only that thread’s stack entry after successful restoration.

### FR-05: Unprivileged Status Inspection (`Get-AwakeStatus` / Aliases `awakestatus`, `gawake`)
- **FR-05.1:** With neither `-Quiet` nor `-Requests`, `Get-AwakeStatus` MUST return a `[PSCustomObject]` with `PSTypeName = 'PSAwake.Status'` containing 13 base properties:
  `ProcessId`, `IsSessionActive`, `NestingDepth`, `SessionMode`, `SourceCommand`, `OperationName`, `StartedAt`, `TargetEndTime`, `Remaining`, `Elapsed`, `OSSystemRequired`, `OSDisplayRequired`, `OSAwayMode`.
- **FR-05.2:** When `-Quiet` (`-q`) is specified, `Get-AwakeStatus` MUST return `[bool]` (`$true` if the calling thread has a tracked frame, including pending restoration, `$false` otherwise) without initializing or querying native status interop.
- **FR-05.3:** If `powrprof.dll` returns `$null` (unavailable/mocked), `OSSystemRequired` and `OSDisplayRequired` MUST be `$null`. `OSAwayMode` MUST be retained as `$null`: the documented query does not supply it.
- **FR-05.4:** For fixed durations, `Remaining` MUST use the monotonic deadline, not the projected `TargetEndTime`. For `-Until`, it MUST use the difference between the resolved deadline and current wall-clock time. Round positive values up to whole seconds and clamp expired timers to `[timespan]::Zero`. With no timed deadline, `Remaining` is `$null`. `Elapsed` MUST be a monotonic snapshot, sampled with `Remaining`, or `$null` when inactive.
- **FR-05.5:** `Get-AwakeStatus` MUST declare `PSAwake.Status`, `[bool]`, and `PSAwake.Request` output forms, using separate output-type attributes for named PowerShell types and .NET types.
- **FR-05.6:** `Get-AwakeStatus -Requests` MUST report published process-bound foreground and background request snapshots for the current Windows user and session, including request ID, mode, display state, owner PID, watched process names and PIDs, and timing where applicable. It MUST ignore invalid or stale owner records and MUST NOT be combined with `-Quiet`.
- **FR-05.7:** `Stop-Awake` MUST support one background request ID or an interactive `-Select` choice in the current user's Windows session. It MUST honor `-WhatIf` and `-Confirm` and MUST NOT terminate the watched process or cancel other requests.

### FR-06: Time, Timezone, DST, ISO-8601 & Culture Resilience
- **FR-06.1:** Time-only `-Until` inputs (e.g., `17:00`, `21:30`, `5:30 PM`, `00:00`) MUST anchor to the calendar date of `[System.TimeZoneInfo]::ConvertTime($Now, $effectiveTz)` in the effective timezone/offset. A repeated local time MUST select the first occurrence later than `$Now`; if no occurrence remains, roll forward by one calendar day without changing its wall-clock hour.
- **FR-06.2:** Full date/time `-Until` inputs (e.g., `2020-01-01 17:00`, `2026-12-14T02:00:00Z`, `2026-12-14T07:30:00+05:30`) MUST NOT roll forward; if `<= $Now`, they MUST throw `PastUntilTimestamp`. An ambiguous local timestamp without an explicit offset uses standard time. Display the local offset in effect at the deadline.
- **FR-06.3:** Unparseable strings, invalid calendar dates (e.g., `2026-02-29`), or out-of-range clocks (`25:00`, `13:30 PM`) MUST throw `InvalidUntilFormat`.
- **FR-06.4:** Non-existent DST spring-forward gap times (e.g., `2026-03-08 02:30` in `Mountain Standard Time`) MUST throw `InvalidDstUntilTime`.
- **FR-06.5:** Multi-day durations (`>= 24h`) MUST format as `{Days}d {hh:mm:ss}` (or `{Days}d {hh:mm:ss.ff}` with `-IncludeMilliseconds`) using `InvariantCulture`, never wrapping modulo 24 hours.
- **FR-06.6:** Parsing and formatting MUST behave deterministically across non-US cultures and calendars (verified under `en-GB`, `fi-FI`, `de-DE`, and `ar-SA`).
- **FR-06.7:** Fixed-duration `Start-Awake` countdowns MUST use monotonic elapsed time starting at acquisition and MUST not shorten or lengthen when the wall clock changes, including a daylight saving time fall-back. `-Until` countdowns MUST track the resolved absolute deadline using current wall-clock time compared in UTC.

### FR-07: Extended Type System & Custom Views
- **FR-07.1:** `PSAwake.Types.ps1xml` MUST define for `PSAwake.Status`:
  - `AliasProperty`: `Active` (`IsSessionActive`), `Mode` (`SessionMode`), `Depth` (`NestingDepth`).
  - `ScriptProperty`: `IsAnyAwake`, `IsIndefinite`, `RemainingFormatted` (`-` when inactive, `Indefinite` when active without `TargetEndTime`, multi-day formatted otherwise), `PromptBadge` (`[AWAKE+DISP]`, `[AWAKE]`, `[OS:AWAKE]`, `[OS:AWAKE+DISP]`, or empty).
  - `PropertySet`: `Summary` (`IsSessionActive`, `SessionMode`, `NestingDepth`, `RemainingFormatted`, `OSSystemRequired`, `OSDisplayRequired`, `OperationName`).
- **FR-07.2:** `PSAwake.Format.ps1xml` MUST define:
  - `PSAwake.Status.TableView`: Compact 7-column default table (`Active`, `SessionMode`, `Depth`, `Remaining`, `OSSystem`, `OSDisplay`, `Operation`).
  - `PSAwake.Status.ListView`: Full 13-property list view for `Format-List`.

### FR-08: Interactive Tab Completion
- **FR-08.1:** `Register-ArgumentCompleter` MUST provide dynamic tab-completion for:
  - `Start-Awake` / `awake`: `-Minutes`, `-Hours`, `-Until`.
  - `Invoke-WithAwake` / `iawake`: `-FilePath` (filtering to directories and supported executable/script extensions, quoting paths containing spaces).

### FR-09: Self-Contained Offline Installer (`Build-PSAwakeInstaller.ps1` -> `dist\Install-PSAwake.ps1`)
- **FR-09.1:** `Build-PSAwakeInstaller.ps1` MUST validate the six runtime files listed in `PSAwake.psd1` `FileList` (`PSAwake.psd1`, `PSAwake.Types.ps1xml`, `PSAwake.Format.ps1xml`, `PSAwake.psm1`, `PSAwake.Worker.ps1`, and `en-US\about_PSAwake.help.txt`), verify manifest/XML/AST syntax, compute UTF-8 BOM SHA-256 hashes, embed payloads as single-quoted escaped PowerShell strings (immune to here-string collisions), AST-validate the generated output, and write `dist\Install-PSAwake.ps1` as UTF-8 with BOM. The builder MUST reject a `FileList` that omits manifest-referenced runtime files, even if those files exist in the checkout. It MUST also reject case-insensitive duplicates, file/directory overlaps, reserved Windows device names, and path components ending in a period before compiling the installer.
- **FR-09.2:** The generated `Install-PSAwake.ps1` MUST support:
  - `-Edition` (`All`, `Desktop`, `Core`)
  - `-Scope` (`CurrentUser`, `AllUsers` with elevation check)
  - `-DocumentsRoot` (CurrentUser sandbox override; relative paths resolve from the current PowerShell filesystem location)
  - `-AddPromptBadge` (idempotent `$PROFILE` wrapper using `# >>> PSAwake Prompt Indicator >>>` / `# <<< PSAwake Prompt Indicator <<<` markers, rendering the badge only when `IsSessionActive` is `$true` and preserving supported profile encoding and bytes outside the managed block, with a backup on replacement; linked, signed, undecodable, or ambiguous profiles are not overwritten; both existing and proposed profile text must parse in the installer host before writing)
  - `-NoImport` (installs files without importing or calling `Get-AwakeStatus`)
  - `-Uninstall` (removes approved module directories before cleaning only the managed `$PROFILE` blocks; defer an edition without removing its files or editing its profile if the matching loaded module owns an active or restore-pending frame on the calling thread or its status cannot be determined; report a profile cleanup failure and continue with other eligible profiles)
  - `-WhatIf` / `-Confirm` (`SupportsShouldProcess = $true`)
- **FR-09.3:** Installed module files MUST be staged transactionally in a unique `.staging-*` directory as UTF-8 with BOM (CRLF), verified against their embedded SHA-256 hashes and `Test-ModuleManifest`, and then activated with same-parent renames. On activation failure, restore any prior version from `.backup-*`; if restoration fails, report both errors and the backup path without deleting the backup. Each approved edition activates independently. Profile edits occur after activation and failures warn without rolling back modules. Automatic import MUST be deferred when a loaded module has an active or restore-pending frame on the calling thread or its status cannot be determined.
- **FR-09.4:** `Install-PSAwake.ps1` MUST execute its body inside an isolated `& { ... }` scriptblock so dot-sourcing does not leak internal variables (`$files`, `$targets`, `$moduleVersion`) or modifies caller `$ErrorActionPreference`.

### FR-10: Local Build & Quality Gate Orchestrator (`Invoke-Build.ps1`)
- **FR-10.1:** `Invoke-Build.ps1` MUST support:
  - Pre-Gate A (`-FixEncoding`): Normalizes repository encodings to match `.editorconfig` and `.gitattributes` (including `docs/**/*.md` and `en-US/*.help.txt`).
  - Pre-Gate B (`-Format`): Auto-formats indentation and whitespace via `Invoke-Formatter` using `PSScriptAnalyzerSettings.psd1`.
  - Gate 1: Manifest validation (`Test-ModuleManifest`) and XML well-formedness checking (`[xml]` parsing, not validation against a schema). Type and format registration and rendering are checked separately by Pester.
  - Gate 2: `PSScriptAnalyzer` strict static analysis (zero warnings/errors).
  - Gate 3: Pinned Pester unit/integration suite (`-SkipTests`, `-Coverage`, `-MinCoverage` defaults to the shared floor in `PSAwake.BuildSettings.psd1`, `-ShowMissed`, `-Verbosity`). Outputs JaCoCo XML to `coverage-local.xml`.
  - Gate 4: Offline installer compilation via `Build-PSAwakeInstaller.ps1` (`-SkipPackage`).
  - `-WorkspacePath` (sandbox execution) and `-PassThru` (`PSAwake.BuildResult` object).

### FR-11: CI/CD & Automated GitHub Releases
- **FR-11.1:** `.github\workflows\ci.yml` MUST trigger on push/PR to `main`/`master`, `merge_group` check requests, and `workflow_dispatch` with read-only permissions (`contents: read`; the test matrix also uses `actions: read`, `pull-requests: read`, and `attestations: read`), pinned actions, and shared build gates sourced from `PSAwake.BuildSettings.psd1`. It defines four Windows job entries on `windows-latest`; `test` and `installer-acceptance` each use a two-edition matrix. Lint, testing, and packaging can start in parallel; installer acceptance waits for packaging:
  1. `lint`: Non-mutating formatting check via `Invoke-Formatter`, manifest validation, and `PSScriptAnalyzer`.
  2. `test`: Matrix across PowerShell 7 (`pwsh`) and Windows PowerShell 5.1 (`powershell`), enforcing the shared coverage floor for the configured coverage targets. A passing fresh leg MUST validate that both NUnit and JaCoCo reports are present and nonempty and upload them by edition and attempt (14-day retention) before recording any optional receipt. Only on a push to `main`, an opt-in policy MAY reuse a successful, fresh, trusted PR result per PowerShell leg for the exact tracked tree and runner/toolchain fingerprint. The current job MUST verify signed evidence from the separate pre-merge recorder and link the original job on a match; on a miss it MUST run the test gate. See [Contributor Workflow](../governance/contributor-workflow.md#pester-evidence-reuse-on-pushes-to-main).
  3. `package`: Compile `dist\Install-PSAwake.ps1`, compute `.sha256`, smoke-test `-AddPromptBadge -WhatIf` and `-Edition Core`, and upload artifacts (30-day retention).
  4. `installer-acceptance`: Download the exact CI installer by artifact ID, check its SHA-256, run lifecycle and native cases in both editions, and retain test reports.

  The `security` job calls the shared security workflow in parallel with the Windows jobs. The CI-only `security-fixtures` job runs the offline Trivy and security-gate fixtures on `ubuntu-24.04` so the POSIX cases execute. The `required` job runs on `ubuntu-24.04` after these jobs and reports the `PSAwake Required` check. It MUST require explicit success from lint, both Pester legs, installer build, both installer acceptance legs, the security fixtures, and the security gate. The run MUST summarize the required results separately from advisory action age.

  A newer run for the same pull request cancels the superseded run; push and manual runs are not cancelled by PR updates.
- **FR-11.2:** `.github\workflows\release.yml` MUST run on `v*` tag pushes and support a verification-only manual rehearsal. A routine release MAY omit rehearsal under the release policy, but MUST NOT omit tagged verification or required human checks. It MUST run the same security gate as CI on the event SHA, in parallel with the build and verification stages:
  1. `build` (`contents: read`): Match the version in the release tag to `PSAwake.psd1`, package the installer and versioned ZIP once, and produce a checksum manifest and release notes. The ZIP MUST use the same normalized runtime bytes as the installer. Preserve the build artifact ID and checksum-manifest SHA-256 as job outputs.
  2. `verify` (`contents: read`): Run pinned PSScriptAnalyzer on Core and pinned Pester on both PowerShell 7 and Windows PowerShell 5.1. Both legs MUST apply the shared coverage floor and retain fresh NUnit and JaCoCo reports by engine and workflow attempt. Both legs MUST verify the hashes and smoke-test the installer and ZIP downloaded by the build artifact ID, compare the manifest-listed runtime files byte-for-byte by SHA-256, and run package lifecycle and real Win32 restoration checks.
  3. `publish` (`environment: release`, `contents: write`, `id-token: write`): On a tag push only, require successful build, both verification legs, and the security gate before publication, redownload that artifact, and fail closed on any mismatch. Sign and verify the exact checksum manifest using Cosign and publish without rebuilding or overwriting an existing release or draft.

> **FR-11 security gate:** Trivy MUST scan committed source and fail on potential secret findings or an unreadable or invalid report. zizmor and Pinact pin/version verification MUST complete successfully. Cancelled, failed, or missing required results MUST NOT pass. Pinact minimum age and Dependabot cooldown report or manage update age but do not block the gate. These checks add no module runtime dependencies. See [Security Gates and Action Updates](../architecture/system-architecture.md#security-gates-and-action-updates).

---

## 3. Non-Functional Requirements

| ID | Category | Requirement |
|---|---|---|
| **NFR-01** | Compatibility | 100% feature parity on Windows PowerShell 5.1 (`Desktop`) and PowerShell 7+ (`Core`). |
| **NFR-02** | Zero Dependencies | Module runtime MUST NOT depend on third-party modules, external binaries, or NuGet packages. |
| **NFR-03** | Least Privilege | All module cmdlets and `-Scope CurrentUser` installs MUST succeed as a standard unprivileged user. |
| **NFR-04** | Security & Privacy | Do not echo raw `ScriptBlock` content in module-generated messages (this does not redact shell transcripts or workload output); no `Invoke-Expression` in module/build code; SHA-256 verification on offline install. |
| **NFR-05** | Test Coverage | CI and release verification MUST require combined Pester command coverage to meet the shared floor for the targets defined in [`PSAwake.BuildSettings.psd1`](../../PSAwake.BuildSettings.psd1) on both Windows test legs, subject to the CI-only reuse policy in `FR-11.1`. |
| **NFR-06** | Static Analysis | Zero `Error` or `Warning` findings across all 46 rules in `PSScriptAnalyzerSettings.psd1`. |
| **NFR-07** | Manifest Hygiene | Explicit `FunctionsToExport` (5) and `AliasesToExport` (4); empty `CmdletsToExport`/`VariablesToExport`; zero `*` wildcards. |
| **NFR-08** | Stream Discipline | Informational messages MUST use Stream 6 (`Write-Information`) and respect `-Quiet`; never `Write-Host` inside module/build scripts (only permitted inside the generated `$PROFILE` prompt wrapper snippet). |

---

## 4. Error Contract

| `FullyQualifiedErrorId` | Source Function | Type | Trigger Condition |
|---|---|---|---|
| `PlatformNotSupported` | `Initialize-AwakeInterop` | Terminating | Running on non-Windows OS |
| `InvalidUntilFormat` | `Resolve-AwakeUntil` | Terminating | Unparseable `-Until`, invalid calendar date, or out-of-range clock |
| `AwakeFileNotFound` | `Resolve-AwakeFilePath` | Terminating | Literal path does not exist |
| `AwakePathIsDirectory` | `Resolve-AwakeFilePath` | Terminating | Literal filesystem path is a directory |
| `UnsupportedFileExtension` | `Resolve-AwakeFilePath` | Terminating | File extension is outside the supported set |
| `AwakePathNotFile` | `Resolve-AwakeFilePath` | Terminating | Literal path refers to a non-filesystem item |
| `PastUntilTimestamp` | `Resolve-AwakeUntil` | Terminating | Full date/time `-Until` is `<= $Now` |
| `InvalidDstUntilTime` | `Resolve-AwakeUntil` | Terminating | `-Until` falls inside a DST spring-forward invalid gap |
| `SetExecutionStateFailed` | `Enter-AwakeState` | Terminating | Initial `SetThreadExecutionState` returns `0` |
| `MergeExecutionStateFailed` | `Enter-AwakeState` | Terminating | Re-applying merged external thread flags returns `0` (after best-effort rollback) |
| `CrossThreadAwakeExit` | `Exit-AwakeState` | Terminating | Exiting a wake-lock frame from a thread other than its owner |
| `InvalidAwakeFrameOwnership` | `Exit-AwakeState` | Terminating | Exiting a wake-lock frame that is not the active top frame on the thread |
| `AwakeInvalidLaunchTarget` | `Resolve-AwakeLaunchTarget` | Terminating | Target is not a supported literal file or non-file absolute URI. |
| `AwakeInvalidLaunchArguments` | `Invoke-WithAwake` | Terminating | Launch arguments supplied for a shortcut or URI. |
| `AwakeInvalidProcessNameRegex` | `ConvertTo-AwakeProcessRegex` | Terminating | Invalid process-name regex. |
| `AwakeProcessNameRegexTimeout` | `Read-AwakeLaunchProcessIdentity` | Terminating | Process-name regex exceeds 50 ms per match. |
| `AwakeShellLaunchFailed` | `Invoke-AwakeShellLaunch` | Terminating | Windows could not open the target. |
| `AwakeLaunchRequiresUserSession` | `Invoke-AwakeLaunchTracking` | Terminating | No local Windows user session. |
| `AwakeLaunchPickerUnavailable` | `Invoke-AwakeLaunchTracking` | Terminating | Always was requested without a supported interactive console. |
| `AwakeLaunchUnresolved` | `Invoke-AwakeLaunchTracking` | Terminating | No unique eligible match, or the selected identity could not be opened, and no picker is available. |
| `AwakeReuseRequiresRegex` | `Invoke-WithAwake` | Terminating | -ReuseExistingProcess was supplied without -ProcessNameRegex. |
| `AwakeBackgroundRequiresNoPicker` | `Invoke-WithAwake` | Terminating | A background launch requested a picker other than Never. |
| `AwakeLaunchBusy` | `Enter-AwakeLaunchGate` | Terminating | The reuse-enabled discovery gate did not become available before the wait limit. No target was opened. |
| `AwakeBackgroundRequestNotFound` | `Stop-Awake` | Terminating | No active background request with that ID is visible to this user and session. |
| `AwakeStopPending` | `Stop-Awake` | Terminating | Cancellation was sent but worker exit was not confirmed within the wait limit. |
| `RestoreExecutionStateFailed` | `Restore-AwakeNativeState` via `Exit-AwakeState` | Non-terminating during public command cleanup | Restoring the prior state is unsuccessful after two attempts; the frame is retained for recovery |

---

## 5. Repository File Inventory

See the [repository file map](../README.md#documentation-and-repository-support-files) for file roles and the distinction between shipped module files, repository scripts, and generated artifacts. The inventory is not a separate product requirement; the offline installer payload is specified in `FR-09.1`.
