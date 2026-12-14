# PSAwake — Detailed Design & Testability Rationale

This document explains *how* `PSAwake` is structured internally, *why* each function and file exists, *why* specific functions were carved out as Pester mock seams, and the engineering trade-offs behind key design decisions.

---

## 1. Core Design Philosophy

1. **Native Win32 API over Synthetic Input:** Using `kernel32.dll!SetThreadExecutionState` and `powrprof.dll!CallNtPowerInformation` communicates intent directly to the Windows Power Manager without interfering with foreground windows, RDP sessions, or endpoint detection and response (EDR) agents.
2. **Inline C# (`Add-Type`) over Precompiled Binaries:** Keeping the P/Invoke definitions inline inside `Initialize-AwakeInterop` preserves a 100% text-based, auditable, zero-binary repository that runs identically on Windows PowerShell 5.1 (`.NET Framework 4.x`) and PowerShell 7+ (`.NET 6/8+`) without shipping architecture-specific DLLs.
3. **Single-Call Acquisition (No Polling Spam):** `ES_CONTINUOUS` (`0x80000000`) tells Windows to hold the execution state until explicitly cleared or until the thread exits. Acquiring once and restoring once in `finally` avoids unnecessary kernel transitions during multi-hour timers.
4. **Defensive Separation of Concerns:** Time parsing, duration formatting, path validation, OS interop, stack management, and user-facing cmdlets are decomposed into small, single-purpose functions so every complex branch can be deterministically verified in Pester without waiting on real clocks or mutating the host OS.

---

## 2. Module Function Allocation (`PSAwake.psm1`)

`PSAwake.psm1` contains **13 functions** (10 private helpers, 3 public cmdlets). Each function has a strict, non-overlapping responsibility:

| Function | Visibility | Responsibility | Primary Reason for Extraction |
|---|---|---|---|
| `Initialize-AwakeInterop` | Private | Validates `$env:OS -eq 'Windows_NT'` and lazily compiles `AwakeInterop.PowerManagement` via `Add-Type`. | Defers `Add-Type` compilation until needed; allows `-WhatIf` tests to assert zero native interop loading. |
| `Invoke-Win32SetExecutionState` | Private | Thin wrapper calling `[AwakeInterop.PowerManagement]::SetThreadExecutionState($RawFlags)`. | **Pester mock seam** for recording exact `uint32` bitmasks, simulating external flags, and injecting `0` failures. |
| `Invoke-Win32GetSystemExecutionState` | Private | Thin wrapper calling `powrprof.dll!CallNtPowerInformation(SystemExecutionState)`. | **Pester mock seam** for testing OS-wide wake flags and `$null` fallback paths deterministically. |
| `Get-AwakeNow` | Private | Returns `[datetimeoffset]::Now`. | **Pester mock seam** for deterministic countdowns and DST fall-back clock-jump simulation. |
| `Format-AwakeDuration` | Private | Formats `[timespan]` as `hh:mm:ss` or `{d}d hh:mm:ss` (with optional `.ff`) using `InvariantCulture`. | Pure function eliminating 24-hour modulo wrap bugs; directly unit-testable via `InModuleScope`. |
| `Resolve-AwakeUntil` | Private | Parses `-Until` strings (time-only, local full date/time, ISO-8601 `Z`/`±HH:mm`) into `[datetimeoffset]`. | Pure dependency-injected parser (`-Now`, `-TimeZone`) isolating timezone, DST gap, leap-year, and culture edge cases. |
| `Resolve-AwakeFilePath` | Private | Validates `-FilePath` exists, is not a directory, and matches allowed extensions (`.ps1`, `.cmd`, `.bat`, `.exe`, `.com`). | Centralizes strict pre-flight validation before acquiring any Win32 wake lock. |
| `Write-AwakeInfo` | Private | Emits Stream 6 (`Write-Information`) records respecting `-Quiet` and caller `InformationAction`. | Ensures consistent, non-polluting status output and eliminates `Write-Host` across the module. |
| `Enter-AwakeState` | Private | Computes effective merged flags, calls Win32 set (with external-flag merge if stack empty), and pushes a frame onto `$script:AwakeStack`. | Single source of truth for composable nesting and external thread-state preservation. |
| `Exit-AwakeState` | Private | Pops frame from `$script:AwakeStack` and restores `PreviousRawState`; emits non-terminating error if restore returns `0`. | Isolates cleanup logic so `finally` blocks in both `Start-Awake` and `Invoke-WithAwake` behave identically. |
| `Get-AwakeStatus` | **Public** | Combines top of `$script:AwakeStack` with `Invoke-Win32GetSystemExecutionState` to emit `PSAwake.Status` (or `[bool]` with `-Quiet`). | User-facing inspection API (`awakestatus`, `gawake`) and data source for `$PROFILE` prompt badge. |
| `Start-Awake` | **Public** | Orchestrates timed (`Duration` / `Until`) or indefinite keep-alive loops with optional `Write-Progress`. | User-facing interactive timer cmdlet (`awake`). |
| `Invoke-WithAwake` | **Public** | Executes a `ScriptBlock` or validated `FilePath` inside a scoped wake lock while preserving output, exceptions, and `$LASTEXITCODE`. | User-facing automation wrapper cmdlet (`iawake`). |

---

## 3. Why Functions Were Allocated for Pester (Mock Seams & Isolation Strategy)

PowerShell/Pester cannot mock static .NET methods (`[AwakeInterop.PowerManagement]::SetThreadExecutionState(...)`) or `[datetimeoffset]::Now` directly. Without deliberate seams, unit tests would either mutate the real OS power state, sleep for real seconds/hours, or depend on the CI runner's local timezone.

Each private seam was designed specifically to unlock deterministic Pester testing:

### 3.1 Win32 Interop Seams (`Initialize-AwakeInterop`, `Invoke-Win32SetExecutionState`, `Invoke-Win32GetSystemExecutionState`)
- **Why separated:** Wrapping each P/Invoke call in its own PowerShell function lets Pester's `Mock -ModuleName PSAwake` intercept calls cleanly.
- **What it enables in Pester:**
  - Proving `-WhatIf` invokes `Initialize-AwakeInterop` and `Invoke-Win32SetExecutionState` **0 times**.
  - Capturing the exact sequence of `uint32` bitmasks (`0x80000001`, `0x80000003`, `0x80000000`) to prove single-call acquisition (no loop spam) and exact restoration.
  - Simulating a pre-existing non-PSAwake thread state (`0x80000002`) to verify the 3-call merge sequence (`0x80000001` -> `0x80000003` -> restore `0x80000002`).
  - Returning `[uint32]0` on the 1st or 2nd call to test `SetExecutionStateFailed`, `MergeExecutionStateFailed`, and `RestoreExecutionStateFailed` (including proving `Exit-AwakeState` failure never masks a workload exception under `$ErrorActionPreference = 'Stop'`).
  - Returning `$null` from `Invoke-Win32GetSystemExecutionState` to verify graceful degradation of OS-wide status properties.

### 3.2 Clock & Timezone Seams (`Get-AwakeNow`, `Resolve-AwakeUntil -Now -TimeZone`)
- **Why separated:** `Start-Awake` reads time exclusively through `Get-AwakeNow`, and `Resolve-AwakeUntil` accepts optional `-Now [datetimeoffset]` and `-TimeZone [TimeZoneInfo]` parameters (defaulting to current time/zone in production).
- **What it enables in Pester:**
  - Mocking `Get-AwakeNow` and `Start-Sleep` lets timed countdown tests complete in milliseconds while exercising `Write-Progress`, `-Until`, and DST fall-back tick sequences (`01:30 MDT -> 01:00 MST -> 01:30 MST`).
  - Passing explicit `-Now` and `-TimeZone` inside `InModuleScope PSAwake` tests UTC-7, UTC+0, UTC+5:30, UTC+14, midnight boundaries (`23:59:59.950`), leap years (`2028-02-28`/`29` vs `2026-02-28`), DST spring-forward gaps (`Mountain Standard Time`), and non-US cultures (`en-GB`, `fi-FI`, `de-DE`, `ar-SA`) with zero flakiness regardless of where the runner is hosted.

### 3.3 Pure Helper Functions (`Format-AwakeDuration`, `Resolve-AwakeFilePath`)
- **Why separated:** Extracting pure transformations allows direct `InModuleScope` boundary testing (23.5h, 24h, 25h, 48h) and fast `-WhatIf` rejection tests for invalid file paths without spinning up sleep loops or child processes.

### 3.4 Stack & Cleanup Separation (`Enter-AwakeState`, `Exit-AwakeState`)
- **Why separated:** Keeping stack mutation and Win32 restoration in dedicated helpers ensures `Start-Awake`, `Invoke-WithAwake`, and `Module.OnRemove` share one consistent state machine. Pester tests can also push synthetic frames onto `$script:AwakeStack` via `InModuleScope` to test `Get-AwakeStatus` remaining-time clamping (`TargetEndTime` in the past -> `[timespan]::Zero`) and `Module.OnRemove` stack draining in isolation.

---

## 4. Pester Test Suite Allocation (`PSAwake.Tests.ps1`)

`PSAwake.Tests.ps1` is organized into **14 numbered `Describe` blocks**, each targeting a distinct behavioral contract or risk surface to achieve `>= 85%` coverage across `PSAwake.psm1`, `Build-PSAwakeInstaller.ps1`, and `Invoke-Build.ps1`:

| Describe Block | Focus Area | Primary Functions / Files Verified |
|---|---|---|
| **1. `-WhatIf` Safety & Secret Redaction** | Ensures zero native interop under `-WhatIf` and verifies via `Start-Transcript` that raw `ScriptBlock` secrets never leak. | `Start-Awake`, `Invoke-WithAwake`, `Initialize-AwakeInterop` |
| **2. Timed Operation & Single Win32 Acquisition** | Proves exactly 2 Win32 calls (1 acquire + 1 restore to prior `0x80000001`). | `Start-Awake`, `Enter-AwakeState`, `Exit-AwakeState` |
| **3. Terminating Error Preservation & Cleanup Isolation** | Verifies workload exceptions propagate even when `Exit-AwakeState` fails under `ErrorActionPreference = 'Stop'`. | `Invoke-WithAwake`, `Exit-AwakeState` |
| **4. Nested `Invoke-WithAwake` Composability** | Simulates OS state across outer `-DisplayOn` + inner System-only call; proves no downgrade and clean baseline restore. | `Invoke-WithAwake`, `Enter-AwakeState`, `Exit-AwakeState`, `Get-AwakeStatus` |
| **5 & 6. `-Until` Time-Only vs. Full Timestamp** | Verifies same-day vs next-day rollover for time-only strings and rejection of past full timestamps. | `Resolve-AwakeUntil`, `Start-Awake` |
| **7. Duration Formatting at 24, 25, and 48 Hours** | Verifies multi-day formatting without modulo-24h wrapping (with and without `-IncludeMilliseconds`). | `Format-AwakeDuration` |
| **8. Strict `-FilePath` Validation** | Rejects missing files, directories, and `.txt`; executes valid `.ps1` with `-ArgumentList`. | `Resolve-AwakeFilePath`, `Invoke-WithAwake` |
| **9. Stream Suppression & `$LASTEXITCODE`** | Verifies Stream 6 (`-InformationVariable`) vs `-Quiet` and native `cmd.exe /c "exit 42"` exit-code preservation. | `Write-AwakeInfo`, `Invoke-WithAwake` |
| **10. Manifest, Format & Types XML Validation** | Validates `PSAwake.psd1` (no `*` wildcards), `[OutputType()]`, `.Format.ps1xml` Table/List rendering, and `.Types.ps1xml` ETS members & `Summary` PropertySet. | `PSAwake.psd1`, `PSAwake.Format.ps1xml`, `PSAwake.Types.ps1xml` |
| **11. `Build-PSAwakeInstaller` E2E Integration** | Compiles installer into `$TestDrive`, checks UTF-8 No BOM & AST, tests missing/bad-syntax failure paths, runs sandboxed `-WhatIf`, install (Desktop+Core + BOM + idempotent `$PROFILE`), `-Uninstall`, dot-sourced `irm \| iex` scope isolation, and `-NoImport`. | `Build-PSAwakeInstaller.ps1`, generated `Install-PSAwake.ps1` |
| **12. Extended Branch Coverage** | Covers `Write-Progress`, `-Until` happy/error paths, indefinite loop interruption, external flag merge & merge-failure, `Get-AwakeStatus` clamping & null OS fallback, `TabExpansion2` completers, and `Module.OnRemove`. | All remaining branches in `PSAwake.psm1` |
| **13. Time, Timezone, DST & Culture Edge Cases** | Matrix tests across 4 UTC offsets, midnight/millisecond/year-end, leap years, invalid dates/clocks, ISO-8601 `Z`/`+05:30`, MST DST spring-forward gaps & fall-back countdowns, and 4 cultures (`en-GB`, `fi-FI`, `de-DE`, `ar-SA`). | `Resolve-AwakeUntil`, `Format-AwakeDuration`, `Start-Awake`, `PSAwake.Types.ps1xml` |
| **14. `Invoke-Build.ps1` Quality Gates & Coverage** | Copies repo into `$TestDrive\SandboxRepo` with a lightweight dummy `PSAwake.Tests.ps1` (preventing infinite Pester recursion) to test `-SkipTests`, `-FixEncoding -Format`, `-Coverage -ShowMissed`, and coverage-failure throwing. | `Invoke-Build.ps1` |

> **Why `Describe 14` uses a dummy `PSAwake.Tests.ps1` in `$TestDrive`:** Because `Invoke-Build.ps1` itself invokes Pester on `PSAwake.Tests.ps1`, running `Invoke-Build.ps1` against the real repository root from inside `PSAwake.Tests.ps1` would cause infinite recursion. Sandboxing a copy in `$TestDrive` with a fast smoke test exercises 100% of `Invoke-Build.ps1`'s gate logic safely and cleanly.

---

## 5. Key Engineering Trade-Offs & Design Decisions

### 5.1 Single-Quoted Payload Embedding in `Build-PSAwakeInstaller.ps1`
- **Problem:** Embedding PowerShell source files (`PSAwake.psm1`) inside a generated installer using here-strings (`@' ... '@`) breaks if the embedded source itself contains `@'`/`'@` at column 0 (which `PSAwake.psm1` does for its inline C# `$typeDef`).
- **Solution:** `Build-PSAwakeInstaller.ps1` normalizes payloads to CRLF, escapes single quotes (`'` -> `''`), and embeds them inside standard single-quoted PowerShell literals, followed by full AST validation (`Parser::ParseInput`) before writing to disk.

### 5.2 `irm | iex` Scope Isolation in `Install-PSAwake.ps1`
- **Problem:** Users frequently run installers via `irm ... | iex` or dot-sourcing, which executes in the caller's scope and can leak internal variables (`$files`, `$targets`) or permanently change `$ErrorActionPreference` to `'Stop'`.
- **Solution:** The generated `Install-PSAwake.ps1` wraps its entire implementation inside an anonymous `& { param(...) ... }` call-operator scriptblock, passing `$PSCmdlet` as `$CallerCmdlet` and `[bool]$WhatIfPreference` as `$IsWhatIf` so `ShouldProcess` and `-WhatIf` still work transparently.

### 5.3 `-NoImport` Option in `Install-PSAwake.ps1`
- **Rationale:** In enterprise `AllSigned` environments, operators must install files to disk, sign them with an internal code-signing certificate, and only then import the module. `-NoImport` also enables silent provisioning and cross-edition staging without loading the module into the installer's current session.

### 5.4 ETS (`.Types.ps1xml`) vs. Formatting (`.Format.ps1xml`) Split
- **Rationale:** Computed properties (`RemainingFormatted`, `PromptBadge`, `IsAnyAwake`, `Elapsed`, `IsIndefinite`) live in `PSAwake.Types.ps1xml` so they are programmatically accessible in scripts and `$PROFILE` prompts (`(Get-AwakeStatus).PromptBadge`), while `PSAwake.Format.ps1xml` remains strictly a presentation layer consuming those properties for compact Table and List views.

### 5.5 Best-Effort `Module.OnRemove`
- **Rationale:** If a user runs `Remove-Module PSAwake -Force` while a synthetic or active frame remains on `$script:AwakeStack`, the `OnRemove` hook restores the baseline `PreviousRawState` and clears the stack so the PowerShell thread is not left permanently holding a wake lock.
