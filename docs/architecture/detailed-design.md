# PSAwake — Detailed Design & Testability Rationale

This document explains *how* `PSAwake` is structured internally, *why* each function and file exists, *why* specific functions were carved out as Pester mock seams, and how key engineering trade-offs map to Architecture Decision Records (`adr/`).

---

## 1. Core Design Philosophy

1. **Native Win32 API over Synthetic Input ([ADR-001](adr/ADR-001-win32-interop-over-synthetic-input.md)):** Using `kernel32.dll!SetThreadExecutionState` and `powrprof.dll!CallNtPowerInformation` communicates intent directly to the Windows Power Manager without interfering with foreground windows, RDP sessions, or endpoint detection and response (EDR) agents.
2. **Inline C# (`Add-Type`) over Precompiled Binaries ([ADR-001](adr/ADR-001-win32-interop-over-synthetic-input.md)):** Keeping the P/Invoke definitions inline inside `Initialize-AwakeInterop` preserves a 100% text-based, auditable, zero-binary repository that runs identically on Windows PowerShell 5.1 (`.NET Framework 4.x`) and PowerShell 7+ (`.NET 6/8+`) without shipping architecture-specific DLLs.
3. **Continuous Requests & Per-Thread Ownership ([ADR-002](adr/ADR-002-thread-local-lock-stacks.md)):** `ES_CONTINUOUS` (`0x80000000`) holds the execution state until explicitly changed or until the OS thread exits. Per-thread stacks preserve nesting. The owning thread updates flags only when needed and confirms restoration before removing frames.
4. **Defensive Separation of Concerns:** Time parsing, duration formatting, path validation, OS interop, per-thread stack management, and user-facing cmdlets are decomposed into small, single-purpose functions so every branch can be deterministically verified in Pester without waiting on real clocks or mutating the host OS.

### PowerShell File Relationships

For file roles and configuration authority, see the [repository file map](../README.md#documentation-and-repository-support-files). Import `PSAwake.psd1`, not a repository wrapper, to load the module and register its Extended Type System (ETS) data and views. [`PSAwake.ps1`](../../PSAwake.ps1) shows status by default and dispatches `-ExportAgentSkills`; [`Export-AwakeAgentSkills.ps1`](../../Export-AwakeAgentSkills.ps1) is a dedicated wrapper around the same exported function. The two scripts, the tests, and the build tooling are not part of the six-file installer payload. `PSAwake.Worker.ps1` is an installed entry point for detached requests, not a source checkout wrapper.

```mermaid
flowchart TB
    User["PowerShell user or caller script"]
    Cli["PSAwake.ps1<br/>Status or agent export"]
    Wrapper["Export-AwakeAgentSkills.ps1<br/>Agent export wrapper"]

    subgraph Payload["Six module and help files"]
        Manifest["PSAwake.psd1<br/>Manifest: version, exports, and files to load"]
        Module["PSAwake.psm1<br/>Command implementations and wake-lock state"]
        Types["PSAwake.Types.ps1xml<br/>Object aliases and computed properties"]
        Format["PSAwake.Format.ps1xml<br/>Table and list views"]
        Help["en-US/about_PSAwake.help.txt<br/>Conceptual help topic"]
        Worker["PSAwake.Worker.ps1<br/>Detached worker entry point"]
        Manifest -->|RootModule| Module
        Manifest -->|TypesToProcess| Types
        Manifest -->|FormatsToProcess| Format
        Format -. reads computed properties from .-> Types
    end

    User -->|Import-Module| Manifest
    User -->|Get-Help about_PSAwake| Help
    Cli -->|imports| Manifest
    Wrapper -->|imports| Manifest
    Module -->|calls via interop| Win["Windows APIs<br/>kernel32.dll and powrprof.dll"]
    Module -->|starts for background requests| Worker
    Worker -->|imports colocated module in child| Manifest
    Module -->|returns| Objects["PSAwake.Status, PSAwake.Request<br/>PSAwake.AgentSkillsExport with -PassThru"]
    Types -->|adds members to| Objects
    Format -->|renders| Objects
    Module -->|Export-AwakeAgentSkills writes| Agent["AGENTS.md, CLAUDE.md,<br/>.agents/skills/keep-alive/SKILL.md"]

    subgraph Verification["Local and GitHub verification"]
        Local["Invoke-Build.ps1<br/>Validate, lint, test, and package"]
        Tests["tests/powershell/<br/>Runtime, status, background, and tooling Pester suites"]
        Rules["PSScriptAnalyzerSettings.psd1<br/>Lint and formatting rules"]
        Hook[".githooks/pre-commit<br/>Checks staged PowerShell and workflow YAML without writing"]
        Ci[".github/workflows/ci.yml"]
        Release[".github/workflows/release.yml"]
        Local -->|runs| Tests
        Local -->|uses| Rules
        Hook -->|uses| Rules
        Ci -->|runs| Tests
        Ci -->|uses| Rules
        Release -->|runs| Tests
        Release -->|uses| Rules
    end

    Tests -->|imports and verifies| Manifest
    Tests -. exercises the builder in a sandbox .-> Builder
    Local -->|calls| Builder
    Ci -->|calls| Builder
    Release -->|calls| Builder
    Payload -->|inputs| Builder["Build-PSAwakeInstaller.ps1<br/>Validates and embeds files and hashes"]
    Builder -->|generates| Installer["dist/Install-PSAwake.ps1"]
    Installer -->|stages, verifies, and writes| Installed["Installed PSAwake version directory"]
    Release -->|publishes| Assets["GitHub Release<br/>Installer, versioned module ZIP, SHA256SUMS.txt"]
    Installer -->|included as an asset| Assets
    Payload -->|included in the ZIP| Assets
```

`PSScriptAnalyzerSettings.psd1` is tooling configuration, not a module manifest. `PSAwake.Format.ps1xml` can display computed members such as `RemainingFormatted` and export counts without creating those members. The release ZIP adds `README.md`, `LICENSE`, and `CHANGELOG.md` to the module and help files; the release workflow also reads the changelog for release notes. For job ordering and the shared security gate, see [System Architecture](system-architecture.md#6-local-build--cicd-pipeline-architecture).

---

## 2. Module Function Allocation (`PSAwake.psm1`)

[`PSAwake.psd1`](../../PSAwake.psd1) declares the public exports. The table describes the responsibilities of the runtime commands and private helpers:

| Function | Visibility | Responsibility | Primary Reason for Extraction |
|---|---|---|---|
| `Initialize-AwakeInterop` | Private | Validates `$env:OS -eq 'Windows_NT'` and lazily compiles `AwakeInteropV3.PowerManagement` via `Add-Type`. | Defers `Add-Type` compilation until needed; allows `-WhatIf` tests to assert zero native interop loading. |
| `Invoke-Win32SetExecutionState` | Private | Thin wrapper calling `[AwakeInteropV3.PowerManagement]::SetThreadExecutionState($RawFlags)`. | **Pester mock seam** for recording exact `uint32` bitmasks, simulating external flags, and injecting `0` failures. |
| `Invoke-Win32GetSystemExecutionState` | Private | Thin wrapper calling `powrprof.dll!CallNtPowerInformation(SystemExecutionState)`. | **Pester mock seam** for testing OS-wide wake flags and `$null` fallback paths deterministically. |
| `Get-AwakeNow` | Private | Returns `[datetimeoffset]::Now`. | Wall-clock seam for absolute deadlines and DST tests. |
| `Get-AwakeLocalTimeZone` | Private | Returns the current local time zone. | Lets the public deadline path use and test explicit zone rules. |
| `Get-AwakeMonotonicTime` | Private | Reads elapsed-clock seconds from `Stopwatch`. | Clock seam for fixed-duration expiry and remaining status. |
| `Get-AwakeSessionLockState` | Private | Queries the current Windows session's lock state. Returns `-1` on failure and writes diagnostics on the Verbose and Debug streams. | Lock/unlock seam independent of the test workstation. Mock `Invoke-Win32QuerySessionLockState` to exercise the diagnostic wrapper without a native call. |
| `Open-AwakeProcessHandle` | Private | Opens a wait-only handle for an existing local process. | Keeps process ownership and handle opening testable. |
| `Test-AwakeProcessExited` | Private | Checks whether the retained process handle is signaled. | Tests target exit without polling a PID or spawning a fixture process. |
| `Format-AwakeDuration` | Private | Formats `[timespan]` as `hh:mm:ss` or `{d}d hh:mm:ss` (with optional `.ff`) using `InvariantCulture`. | Pure function eliminating 24-hour modulo wrap bugs; directly unit-testable via `InModuleScope`. |
| `Resolve-AwakeUntil` | Private | Parses `-Until` strings (time-only, local full date/time, ISO-8601 `Z`/`±HH:mm`) into `[datetimeoffset]`. | Pure dependency-injected parser (`-Now`, `-TimeZone`) isolating timezone, cross-date, DST gap, leap-year, and culture edge cases. |
| `Resolve-AwakeFilePath` | Private | Validates `-FilePath` exists, is not a directory, and matches allowed extensions (`.ps1`, `.cmd`, `.bat`, `.exe`, `.com`). | Centralizes strict pre-flight validation before acquiring any Win32 wake lock. |
| `Write-AwakeInfo` | Private | Emits Stream 6 (`Write-Information`) records respecting `-Quiet` and caller `InformationAction`. | Ensures consistent, non-polluting status output and eliminates `Write-Host` across the module. |
| `Get-AwakeThreadStack` | Private | Retrieves (or lazily creates with `-Create`) the current thread's `Stack[object]` inside `$script:AwakeStacks` keyed by `CurrentManagedThreadId`. | Centralizes thread-local stack lookup/creation for concurrent runspace safety ([ADR-002](adr/ADR-002-thread-local-lock-stacks.md)) and `InModuleScope` inspection. |
| `Enter-AwakeState` | Private | Recovers pending restores before acquiring, merges inherited flags, and records the prior state. If a failed merge cannot be rolled back, retains a pending frame. | Preserves composable nesting and external thread state. |
| `Restore-AwakeNativeState` | Private | Restores a prior mask on the owning thread, with one retry. | Shares restore handling between frame release and module unload. |
| `Exit-AwakeState` | Private | Verifies ownership, restores the saved flags, and removes frames only on success. An outer unwind may pass completed pending children but not live frames. | Applies the same cleanup rules to `Start-Awake` and `Invoke-WithAwake`. |
| `Invoke-AwakeDisplayUpdate` | Private | Updates the active frame's display request on its owning thread, preserving inherited flags. | Separates lock-state polling from native state mutation. |
| `Get-AwakeAgentSkillTemplate` | Private | Returns the built-in templates keyed by destination path. | Keeps template content separate from file writing and cleanup in `Export-AwakeAgentSkills`. |
| `Get-AwakeStatus` | **Public** | Combines top of the current thread's stack (`Get-AwakeThreadStack`) with `Invoke-Win32GetSystemExecutionState` to emit a `PSAwake.Status` snapshot. `-Quiet` reads only the stack and returns `[bool]`; `-Requests` lists published request records instead. | User-facing inspection API (`awakestatus`, `gawake`) and data source for `$PROFILE` prompt badge. |
| `Start-Awake` | **Public** | Orchestrates foreground or detached keep-alive by elapsed duration, absolute deadline, process lifetime, or cancellation. Optional lock awareness updates only display on the owner thread. | User-facing interactive timer cmdlet (`awake`). |
| `Invoke-WithAwake` | **Public** | Executes a `ScriptBlock` or validated `FilePath` inside a scoped wake lock while preserving output, exceptions, and `$LASTEXITCODE`. Tracks brokered launches in the foreground or via a detached worker. | User-facing automation wrapper cmdlet (`iawake`). |
| `Stop-Awake` | **Public** | Selects an active background request and signals its worker using the request ID, then checks for worker exit. | Releases only the selected request, without terminating the watched process. |
| `Invoke-AwakeDetachedWorker` / `Invoke-AwakeRequestWorker` | Private | Parent-side worker launch and startup acknowledgement; child-side validation and dispatch. | Keeps protocol and command handling testable without transferring a native frame. |
| `Register-AwakeRequest` / `Sync-AwakeRequestSnapshot` / `Read-AwakeRequestRecord` | Private | Publish and update request files; verify owner identity when reading. | Separates cross-console visibility from thread-affine native state. |
| `Get-AwakeAgentPathKind` | Private | Checks file kinds and linked ancestors before export or cleanup. | Preserves paths outside the owned export set. |
| `Get-AwakeAgentExportHash` | Private | Computes a SHA-256 marker bound to the original export path and body. | Separates unchanged generated files from edited or moved copies. |
| `Test-AwakeManagedAgentFile` | Private | Validates the marker and exact content before cleanup. | Leaves older or unowned files unchanged. |
| `Export-AwakeAgentSkills` | **Public** | Generates or cleans `AGENTS.md`, `CLAUDE.md`, and `.agents/skills/keep-alive/SKILL.md` using UTF-8 (no BOM) and LF line endings, returning `PSAwake.AgentSkillsExport` with `-PassThru`. | Consolidates AI agent bootstrapping templates into the module as a single source of truth. |

---

## 3. Why Functions Were Allocated for Pester (Mock Seams & Isolation Strategy)

PowerShell/Pester cannot mock static .NET methods (`[AwakeInteropV3.PowerManagement]::SetThreadExecutionState(...)`) or `[datetimeoffset]::Now` directly. Without deliberate seams, unit tests would either mutate the real OS power state, sleep for real seconds/hours, or depend on the CI runner's local timezone.

Each private seam was designed specifically to unlock deterministic Pester testing:

### 3.1 Win32 Interop Seams (`Initialize-AwakeInterop`, `Invoke-Win32SetExecutionState`, `Invoke-Win32GetSystemExecutionState`)
- **Why separated:** Wrapping each P/Invoke call in its own PowerShell function lets Pester's `Mock -ModuleName PSAwake` intercept calls cleanly.
- **What it enables in Pester:**
  - Proving `-WhatIf` invokes `Initialize-AwakeInterop` and `Invoke-Win32SetExecutionState` **0 times**.
  - Capturing the exact sequence of `uint32` bitmasks (`0x80000001`, `0x80000003`, `0x80000000`) to prove single-call acquisition (no loop spam) and exact restoration.
  - Simulating a pre-existing non-PSAwake thread state (`0x80000002`) to verify the 3-call merge sequence (`0x80000001` -> `0x80000003` -> restore `0x80000002`), as well as best-effort rollback when the merge call returns `0`.
  - Returning `[uint32]0` on acquisition, merge, or restoration to test `SetExecutionStateFailed`, `MergeExecutionStateFailed`, and `RestoreExecutionStateFailed` (including proving `Exit-AwakeState` failure never masks a workload exception under `$ErrorActionPreference = 'Stop'`).
  - Returning `$null` from `Invoke-Win32GetSystemExecutionState` to verify graceful degradation of OS-wide status properties.

### 3.2 Clock & Timezone Seams (`Get-AwakeNow`, `Resolve-AwakeUntil -Now -TimeZone`)
- **Why separated:** `Start-Awake` reads wall time through `Get-AwakeNow` and elapsed time through `Get-AwakeMonotonicTime`, and reads the local zone through `Get-AwakeLocalTimeZone`. It passes that zone explicitly to `Resolve-AwakeUntil`, which accepts optional `-Now [datetimeoffset]` and `-TimeZone [TimeZoneInfo]` parameters (defaulting to current time/zone in production).
- **What it enables in Pester:**
  - Mocking the clock seams and `Start-Sleep` lets timed countdown tests complete in milliseconds while exercising `Write-Progress`, `-Until`, and DST fall-back tick sequences (`01:30 MDT -> 01:00 MST -> 01:30 MST`).
  - Passing explicit `-Now` and `-TimeZone` inside `InModuleScope PSAwake` tests UTC-7, UTC+0, UTC+5:30, UTC+14, cross-date UTC/local boundaries, midnight boundaries (`23:59:59.950`), leap years (`2028-02-28`/`29` vs `2026-02-28`), DST spring-forward gaps (`Mountain Standard Time`), and non-US cultures (`en-GB`, `fi-FI`, `de-DE`, `ar-SA`) with zero flakiness regardless of runner location.

### 3.3 Pure Helper Functions (`Format-AwakeDuration`, `Resolve-AwakeFilePath`)
- **Why separated:** Extracting pure transformations allows direct `InModuleScope` boundary testing (23.5h, 24h, 25h, 48h) and fast `-WhatIf` rejection tests for invalid file paths without spinning up sleep loops or child processes.

### 3.4 Per-Thread Stack & Ownership Helpers (`Get-AwakeThreadStack`, `Enter-AwakeState`, `Exit-AwakeState`)
- **Why separated:** Keeping per-thread stack lookup, mutation, ownership validation, and Win32 restoration in dedicated helpers ensures `Start-Awake`, `Invoke-WithAwake`, and `Module.OnRemove` share one consistent state machine. Pester tests can push synthetic frames onto `Get-AwakeThreadStack -Create` via `InModuleScope` to verify `Get-AwakeStatus` remaining-time clamping, `CrossThreadAwakeExit`, `InvalidAwakeFrameOwnership`, concurrent non-LIFO runspaces, and `Module.OnRemove` cleanup in isolation.

### 3.5 Brokered launch discovery and tracking

`Invoke-WithAwake` creates the existing wake frame and delegates shell launch and waiting to `Invoke-AwakeLaunchTracking`. `Get-AwakeLaunchSnapshot` projects only session-local process identities; `Get-AwakeLaunchCandidateSet` uses the existing elapsed clock seam. `Show-AwakeLaunchPicker` enriches only offered same-session rows. `Open-AwakeLaunchProcessHandle` rechecks identity before and after opening the existing synchronize-only handle; the steady-state loop needs no enumeration. Tests can substitute process reads, activation, picker, clock, and native waits independently. See [ADR-005](adr/ADR-005-brokered-launch-tracking.md).

---

## 4. Pester Test Suite Allocation

Contributor tests under [`tests/powershell/`](../../tests/powershell/) are organized into runtime, status, [background](../../tests/powershell/PSAwake.Background.Tests.ps1), and tooling suites. The tooling suite includes a tagged-report fixture that runs in a child PowerShell process. See [Test Strategy](../verification/test-strategy.md) for coverage policy and the [Traceability Matrix](../verification/traceability-matrix.md) for requirement mappings.

| Describe Block | Focus Area | Primary Functions / Files Verified |
|---|---|---|
| **1. `-WhatIf` Safety & Secret Redaction** | Checks zero native interop under `-WhatIf` and verifies that PSAwake preview output does not include the script-block source in the transcript fixture. | `Start-Awake`, `Invoke-WithAwake`, `Initialize-AwakeInterop` |
| **2. Timed Operation & Single Win32 Acquisition** | Proves exactly 2 Win32 calls (1 acquire + 1 restore to prior `0x80000001`). | `Start-Awake`, `Enter-AwakeState`, `Exit-AwakeState` |
| **3. Terminating Error Preservation & Cleanup Isolation** | Verifies workload exceptions propagate even when `Exit-AwakeState` fails under `ErrorActionPreference = 'Stop'`. | `Invoke-WithAwake`, `Exit-AwakeState` |
| **4. Nested `Invoke-WithAwake` Composability** | Simulates OS state across outer `-DisplayOn` + inner System-only call; proves no downgrade and clean baseline restore. | `Invoke-WithAwake`, `Enter-AwakeState`, `Exit-AwakeState`, `Get-AwakeStatus` |
| **5 & 6. `-Until` Time-Only vs. Full Timestamp** | Verifies same-day vs next-day rollover for time-only strings and rejection of past full timestamps. | `Resolve-AwakeUntil`, `Start-Awake` |
| **7. Duration Formatting at 24, 25, and 48 Hours** | Verifies multi-day formatting without modulo-24h wrapping (with and without `-IncludeMilliseconds`). | `Format-AwakeDuration` |
| **8. Strict `-FilePath` Validation** | Rejects missing files, directories, and `.txt`; executes valid `.ps1` with `-ArgumentList`; accepts `.com`. | `Resolve-AwakeFilePath`, `Invoke-WithAwake` |
| **9. Stream Suppression & `$LASTEXITCODE`** | Verifies Stream 6 (`-InformationVariable`) vs `-Quiet` and native `cmd.exe /c "exit 42"` exit-code preservation. | `Write-AwakeInfo`, `Invoke-WithAwake` |
| **10. Manifest, Format & Types XML Validation** | Validates `PSAwake.psd1` (no `*` wildcards), `[OutputType()]`, `.Format.ps1xml` Table/List rendering, and `.Types.ps1xml` ETS members & `Summary` PropertySet. | `PSAwake.psd1`, `PSAwake.Format.ps1xml`, `PSAwake.Types.ps1xml` |
| **11. `Build-PSAwakeInstaller` E2E Integration** | Compiles installer into `$TestDrive`, checks UTF-8 BOM & AST, tests missing/bad-syntax failure paths, runs sandboxed `-WhatIf`, transactional install (Desktop+Core + `en-US\` + BOM + idempotent `$PROFILE`), `-Uninstall`, relative build output paths, local dot-sourced scriptblock scope isolation, and `-NoImport`. | `Build-PSAwakeInstaller.ps1`, generated `Install-PSAwake.ps1` |
| **12. Extended Branch Coverage** | Covers `Write-Progress`, `-Until` happy/error paths, indefinite loop interruption, external flag merge & merge-failure rollback, `Get-AwakeStatus` clamping & null/external-OS `-Quiet` semantics, `TabExpansion2` completers, `Module.OnRemove`, frame ownership errors, and concurrent non-LIFO runspaces. | Runtime, status, completion, and cleanup paths in `PSAwake.psm1` |
| **13. Time, Timezone, DST & Culture Edge Cases** | Matrix tests across 4 UTC offsets, cross-date UTC/MST boundary, midnight/millisecond/year-end, leap years, invalid dates/clocks, ISO-8601 `Z`/`+05:30`, MST DST spring-forward gaps & fall-back countdowns, and 4 cultures (`en-GB`, `fi-FI`, `de-DE`, `ar-SA`). | `Resolve-AwakeUntil`, `Format-AwakeDuration`, `Start-Awake`, `PSAwake.Types.ps1xml` |
| **14. Agent Skills Export** | Verifies generated filenames and encoding, skip/overwrite behavior, `-WhatIf`, `-Clean`, and both repository wrappers. | `Export-AwakeAgentSkills`, `Get-AwakeAgentSkillTemplate`, `PSAwake.ps1`, `Export-AwakeAgentSkills.ps1` |
| **15. `Invoke-Build.ps1` Quality Gates & Coverage** | Exercises the format, package, and coverage gate decisions in a sandbox with `Invoke-Pester` mocked. | `Invoke-Build.ps1` |
| **Tagged report fixture** | Verifies real NUnit and JaCoCo output in a clean same-edition PowerShell process. | `Invoke-Build.ps1` |
| **16. Verified Release Bootstrap** | Tests stable tag resolution, confirmation, checksum and signature failure handling, and `-VerifyOnly`, using substituted network and Cosign results. | `Install-PSAwakeVerified.ps1` |
| **17. Staged Formatting** | Verifies the staged source drives the result and neither the working file nor the index changes on pass or failure. | `tools/Test-PSAwakeStagedFormatting.ps1` |
| **18. Wake Lifecycle** | Verifies monotonic timing, lock-state transitions, PID handle lifetime, pending restore recovery, and cleanup before progress. | `PSAwake.psm1` |
| **19. Brokered Launch Tracking** | Validates the launch contract, session isolation, regex and picker decisions, PID reuse, and lifetime cleanup with substituted process and shell seams. | `PSAwake.psm1` |
| **Background requests and launch picker** ([suite](../../tests/powershell/PSAwake.Background.Tests.ps1)) | Exercises worker dispatch and rejection, request publication and cleanup, PID identity checks, registry updates, cancellation, and picker input. Most cases use an in-process worker fixture; the failed startup acknowledgement also runs against a real Windows child process. | `Invoke-AwakeRequestWorker`, `Invoke-AwakeDetachedWorker`, request registry helpers, `Stop-Awake`, and launch picker helpers |

> **Why `Describe 15` isolates Pester:** A nested `Invoke-Pester` in the outer test process can interfere with coverage collection. The in-process gate tests stub Pester results and run against a separate sandbox. The tagged-report fixture uses a minimal suite in a fresh process of the same edition to verify real reports without changing the outer collector.

---

## 5. Key Engineering Decisions & ADR Cross-Reference

Architectural trade-offs are recorded in dedicated Architecture Decision Records under [`docs/architecture/adr/`](adr/README.md):

| ADR | Summary |
|---|---|
| [ADR-001: Official Win32 Interop via Lazy Inline C#](adr/ADR-001-win32-interop-over-synthetic-input.md) | Why `SetThreadExecutionState` and `CallNtPowerInformation` via lazy `Add-Type` were chosen over synthetic HID input or precompiled binaries. |
| [ADR-002: Per-Thread Composable Lock Stacks](adr/ADR-002-thread-local-lock-stacks.md) | Why `$script:AwakeStacks` uses a `ConcurrentDictionary` of per-thread LIFO stacks with frame ownership validation and scoped `Module.OnRemove` cleanup. |
| [ADR-003: Single-Quoted Offline Installer & Transactional Staging](adr/ADR-003-single-quoted-installer-packaging.md) | Why `Build-PSAwakeInstaller.ps1` embeds payloads as single-quoted strings, isolates dot-sourced installer scope, supports `-NoImport`, and stages files transactionally. |
| [ADR-004: Extended Type System & Formatting View Split](adr/ADR-004-ets-types-and-format-split.md) | Why computed status properties live in `PSAwake.Types.ps1xml` while `PSAwake.Format.ps1xml` remains a pure presentation layer. |
