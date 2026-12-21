# PSAwake — Requirements Traceability Matrix (RTM)

This matrix provides bidirectional V-Model traceability across the [Software Requirements Specification (SRS)](../requirements/srs.md), [Behavioral Specification](../requirements/behavioral-spec.md), [Detailed Design](../architecture/detailed-design.md), and automated verification gates in `PSAwake.Tests.ps1`, `Invoke-Build.ps1`, and `.github/workflows/`.

---

## 1. Functional Requirements Traceability (`FR-01` – `FR-11`)

| Req ID | Requirement Summary | Behavioral Spec | Implementation (`PSAwake.psm1` / Tooling) | Verification (`PSAwake.Tests.ps1` / CI) |
|---|---|---|---|---|
| **FR-01.1 – FR-01.2** | Official `kernel32.dll!SetThreadExecutionState` bitmasks (`0x80000000`, `0x01`, `0x02`, `0x40`); no synthetic HID input | §1.1 | `Initialize-AwakeInterop`, `Invoke-Win32SetExecutionState`, `Enter-AwakeState`, `Exit-AwakeState` | `Describe 2` (*Acquires state once*), `Describe 4` (*Keeps outer DisplayOn lock active*), `Describe 12` (*Executes indefinite loop*) |
| **FR-01.3** | Unprivileged `powrprof.dll!CallNtPowerInformation` (`SystemExecutionState = 16`) | §1.2 | `Initialize-AwakeInterop`, `Invoke-Win32GetSystemExecutionState`, `Get-AwakeStatus` | `Describe 10` (*Evaluates ScriptProperties and AliasProperties*), `Describe 12` (*Returns $false for Get-AwakeStatus -Quiet*) |
| **FR-01.4 – FR-01.5** | Non-Windows `PlatformNotSupported` guard & lazy `Add-Type` (never loaded during `-WhatIf`) | §1.4, §3.1, §3.2 | `Initialize-AwakeInterop`, `Start-Awake`, `Invoke-WithAwake` | `Describe 1` (*Does not load Win32 interop or alter power state under -WhatIf*) |
| **FR-02.1 – FR-02.5** | `Start-Awake` (`awake`) `Duration` & `Until` sets, single Win32 acquire, `Write-Progress`, `finally` restore, `[OutputType([void])]` | §3.1 | `Start-Awake`, `Get-AwakeNow`, `Format-AwakeDuration` | `Describe 2` (*Acquires state once*), `Describe 10` (*Declares explicit [OutputType()]*), `Describe 12` (*Updates Write-Progress*, *Runs happy-path -Until*, *Executes indefinite loop*) |
| **FR-03.1 – FR-03.5** | `Invoke-WithAwake` (`iawake`) `ScriptBlock` & strict `FilePath` (`.ps1`, `.cmd`, `.bat`, `.exe`, `.com`), `-ArgumentList`, pipeline & `$LASTEXITCODE` passthrough | §3.2 | `Invoke-WithAwake`, `Resolve-AwakeFilePath` | `Describe 8` (*Rejects missing files...*, *Executes a valid .ps1*, *Accepts .com files*), `Describe 9` (*Preserves native executable $LASTEXITCODE*) |
| **FR-03.6** | Workload exception propagation isolated from `Exit-AwakeState` cleanup errors under `ErrorActionPreference = 'Stop'` | §2.3, §6.1 | `Invoke-WithAwake`, `Exit-AwakeState` | `Describe 3` (*Restores prior state and preserves the workload exception*, *Does not mask the workload exception*) |
| **FR-03.7** | Secret redaction in `-WhatIf` and transcripts via `-Name` / safe labels | §3.2 | `Invoke-WithAwake`, `Write-AwakeInfo` | `Describe 1` (*Never echoes raw ScriptBlock secrets into transcript/host output during -WhatIf*) |
| **FR-04.1** | Per-thread LIFO stacks (`$script:AwakeStacks`) & ownership enforcement (`CrossThreadAwakeExit`, `InvalidAwakeFrameOwnership`) | §1.3, §2.1, §2.3, §5 | `Get-AwakeThreadStack`, `Enter-AwakeState`, `Exit-AwakeState` | `Describe 12` (*Rejects cross-thread Exit-AwakeState and invalid frame ownership tokens*, *Isolates per-thread wake-lock stacks across concurrent runspaces*) |
| **FR-04.2 – FR-04.4** | Bitwise-OR flag merging (nested & pre-existing external flags), rollback on merge failure (`MergeExecutionStateFailed`), error IDs | §2.2, §2.3, §5, §6.1 | `Enter-AwakeState`, `Exit-AwakeState` | `Describe 4` (*Keeps outer DisplayOn lock active*), `Describe 12` (*Merges pre-existing non-PSAwake DisplayRequired flags*, *Rolls back to PreviousRawState*, *Throws terminating error when Enter-AwakeState fails*) |
| **FR-04.5** | Per-thread best-effort restoration on `Module.OnRemove` | §2.4 | `PSAwake.psm1` (`OnRemove` handler), `Get-AwakeThreadStack` | `Describe 12` (*Clears active stack and restores thread state during module OnRemove*) |
| **FR-05.1 – FR-05.5** | `Get-AwakeStatus` (`awakestatus`, `gawake`) 12 base properties, session-scoped `-Quiet` `[bool]`, `$null` OS fallback, zero clamping | §3.3 | `Get-AwakeStatus` | `Describe 10` (*Renders all 12 properties*, *Declares explicit [OutputType()]*), `Describe 12` (*Computes positive and zero Remaining spans*, *Returns $false for Get-AwakeStatus -Quiet*) |
| **FR-06.1 – FR-06.7** | `-Until` timezone-converted local date anchoring, next-day rollover vs `PastUntilTimestamp`, `InvalidUntilFormat`, `InvalidDstUntilTime`, `>24h` formatting, DST fall-back timer, multi-culture parity | §4.1, §4.2, §6.2, §6.3 | `Resolve-AwakeUntil`, `Format-AwakeDuration`, `Start-Awake` | `Describe 5 & 6`, `Describe 7`, `Describe 13` (all 8 parameterized timezone, midnight, leap-year, ISO-8601, MST DST, and 4-culture suites) |
| **FR-07.1 – FR-07.2** | `.Types.ps1xml` (`Active`, `Mode`, `Depth`, `IsAnyAwake`, `IsIndefinite`, `Elapsed`, `RemainingFormatted`, `PromptBadge`, `Summary`) & `.Format.ps1xml` Table/List views | §3.3 | `PSAwake.Types.ps1xml`, `PSAwake.Format.ps1xml` | `Describe 10` (*PSAwake.Format.ps1xml Schema & Registration*, *PSAwake.Types.ps1xml ETS Computed Members*) |
| **FR-08.1** | Dynamic `Register-ArgumentCompleter` for `-Minutes`, `-Hours`, `-Until`, and `-FilePath` | — | `PSAwake.psm1` (Completer registration block) | `Describe 12` (*Completes -Minutes, -Hours, -Until, and -FilePath parameters via TabExpansion2*) |
| **FR-09.1 – FR-09.4** | Self-contained installer, hash and BOM checks, sandboxed install, rollback, conditional import, relative output and Documents paths, profile protection, and rollback-failure diagnostics | — | `Build-PSAwakeInstaller.ps1` | `Describe 11` and `tools/PSAwake.Release.Tests.ps1` against the exact release installer on both engines |
| **FR-10.1** | `Invoke-Build.ps1` pre-gates (`-FixEncoding`, `-Format`) and 4 validation gates (`-Coverage`, `-MinCoverage`, `-ShowMissed`, `-PassThru`) | — | `Invoke-Build.ps1` | `Describe 15` (sandboxed build gates, coverage threshold, and real tagged NUnit/JaCoCo export) |
| **FR-11.1 – FR-11.2** | Shared gates, build-once release, package README links, and signing the tested assets | — | `.github/workflows/ci.yml`, `.github/workflows/release.yml`, `PSAwake.BuildSettings.psd1` | PR checks; manual release rehearsal; both Windows artifact and lifecycle jobs; signed-tag publish run |

The [advisory security workflows](../architecture/system-architecture.md#advisory-security-checks-and-action-updates) provide supplemental signals; they are not verification evidence for the required CI or release gates above.

---

## 2. Non-Functional Requirements Traceability (`NFR-01` – `NFR-08`)

| Req ID | Category | Implementation Mechanism | Verification Gate |
|---|---|---|---|
| **NFR-01** | Desktop 5.1 & Core 7+ Parity | `#Requires -Version 5.1`, `CompatiblePSEditions = @('Desktop', 'Core')`, PS 5.1-compatible syntax, UTF-8 BOM installed files | `ci.yml` & `release.yml` matrix (`pwsh` + `powershell`), `PSUseCompatibleSyntax` rule, `Describe 11` |
| **NFR-02** | Zero Runtime Dependencies | Inline C# P/Invoke in `PSAwake.psm1`, built-in .NET types only | `PSAwake.psd1` (`RequiredModules` unset), `Describe 10`, `Describe 11` |
| **NFR-03** | Least Privilege | Unprivileged `SetThreadExecutionState` & `CallNtPowerInformation`, `-Scope CurrentUser` default | `Describe 4`, `Describe 10`, `Describe 11`, unprivileged CI runner execution |
| **NFR-04** | Security & Privacy | Safe `-Name` labels for PSAwake messages, payload hashes, and verified bootstrap | `Describe 1` (module-generated preview output), `Describe 11` (payload SHA-256), `Describe 16` (bootstrap with injected verifier and download results), `PSAvoidUsingInvokeExpression` rule |
| **NFR-05** | Test Coverage (`>= 85%`) | Shared threshold and coverage targets in `PSAwake.BuildSettings.psd1` | `Invoke-Build.ps1 -Coverage`, both CI and release Windows matrices, `Describe 15` |
| **NFR-06** | Static Analysis (0 Warnings) | 46 rules configured in `PSScriptAnalyzerSettings.psd1` | `Invoke-Build.ps1` Gate 2, `ci.yml` (`lint`), `release.yml` (`verify`); `Describe 17` covers the separate read-only staged-formatting helper |
| **NFR-07** | Manifest Hygiene | Explicit `FunctionsToExport` (4) and `AliasesToExport` (4), zero `*` wildcards | `Describe 10` (*Passes Test-ModuleManifest with expected metadata and zero wildcard exports*), `PSUseToExportFieldsInManifest` |
| **NFR-08** | Stream Discipline | `Write-AwakeInfo` / `Write-Information` (Stream 6), `-Quiet` switch, zero `Write-Host` in module/build scripts | `Describe 9` (*Suppresses stream 6 Information records*), `PSAvoidUsingWriteHost` rule |
