# 05 — Architecture Views, Contracts, and ADRs

**Artifact ID:** ARC-001  
**Version:** v0.4  
**Date:** 2026-12-17  
**Primary Owner:** Software Architect (`software-architect`)  
**Status:** Active — Reconciled with Audit Patches `#2`–`#8`  

---

## 2. Component Ownership Model
| Component ID | Component Name | Primary Responsibility | Covered Requirements | Allowed Outbound Dependencies | Explicitly Forbidden Couplings | Trace Tags |
|---|---|---|---|---|---|---|
| CMP-001 | Core Workspace Baseline | Maintain canonical `PS-Tools` artifacts and lifecycle rules. | RQ-001 | `STD-001`, `REG-001` | Exceeding `10,000`-char instruction cap | RQ-001, INT-001, ADR-001, WP-001, TC-001 |
| CMP-002 | PSAwake Runtime Module (`PSAwake.psm1`, `PSAwake.psd1`) | Expose 3 public cmdlets (`Start-Awake`, `Invoke-WithAwake`, `Get-AwakeStatus`), private helpers, thread-local `$script:AwakeStacks` (`ConcurrentDictionary`), and lazy `Add-Type` Win32 interop. | RQ-002–RQ-007 | Windows `kernel32.dll`, `powrprof.dll` | Third-party modules, `Write-Host`, `Invoke-Expression`, PS 7-only syntax | RQ-002–RQ-007, INT-002, INT-003, ADR-002, ADR-003, ADR-005 |
| CMP-003 | ETS & Presentation Layer (`PSAwake.Types.ps1xml`, `PSAwake.Format.ps1xml`) | Provide `PSAwake.Status` computed properties (`PromptBadge`, `RemainingFormatted`, `Summary` PropertySet) and Table/List views. | RQ-006, RQ-007 | `CMP-002` (`PSAwake.Status` objects) | Direct Win32 calls or culture-dependent formatting | RQ-006, RQ-007, INT-003 |
| CMP-004 | Offline Installer Compiler (`Build-PSAwakeInstaller.ps1`) | Validate source AST/XML/manifest and compile self-contained `dist\Install-PSAwake.ps1` with transactional `.staging-*`/`.backup-*` SHA-256 + BOM verification. | RQ-008 | `CMP-002`, `CMP-003` | Here-string payload embedding (`@' ... '@`) | RQ-008, INT-004, ADR-004 |
| CMP-005 | Quality Gates & CI/CD (`Invoke-Build.ps1`, `ci.yml`, `release.yml`) | Enforce non-mutating PR lint (`contents: read`), 46 `PSScriptAnalyzer` rules (`1.23.0`), Pester (`5.7.1`) `>= 85%` coverage on PS 5.1/7+, SHA-pinned Actions, and `environment: release` publishing. | RQ-008 | `CMP-002`–`CMP-004`, `PSScriptAnalyzer`, `Pester` 5+ | Mutating host OS power state during tests or pushing commits from PR workflows | RQ-008, INT-004, ADR-005 |

## 3. Interface & Contract Catalog
| Contract ID | Interface Name | Provider | Consumer | Protocol / Data Schema | Error & Failure Semantics | Versioning / Compatibility Rule | Trace Tags |
|---|---|---|---|---|---|---|---|
| INT-001 | Canonical Artifact & Handoff Schema | `CMP-001` | All skills | UTF-8 Markdown with 5 header fields and 11-section `STD-001` handoffs | Validator exits `1` on schema or link mismatch | Governed by `STD-001` v1.0 | RQ-001, CMP-001, STD-001, ADR-001, TC-001 |
| INT-002 | Win32 Power Management FFI | Windows OS (`kernel32.dll`, `powrprof.dll`) | `CMP-002` (`AwakeInterop.PowerManagement`) | `SetThreadExecutionState(uint32) -> uint32`; `CallNtPowerInformation(16, NULL, 0, &uint32, 4) -> int32` | `0` triggers `SetExecutionStateFailed` / `MergeExecutionStateFailed` / `RestoreExecutionStateFailed`; non-0 `CallNtPowerInformation` yields `$null` OS flags | Windows ABI (`stdcall`), PS 5.1 + 7+ | RQ-002, RQ-005, CMP-002, ADR-002 |
| INT-003 | Public Cmdlet & Error Contract | `CMP-002`, `CMP-003` | PowerShell Users / Scripts | `Start-Awake` (`[void]`), `Invoke-WithAwake` (`[psobject]`), `Get-AwakeStatus` (`PSAwake.Status` / `[bool]`) | Typed `FullyQualifiedErrorId` codes (`specification.md` Sec. 5 plus `CrossThreadAwakeExit`, `InvalidAwakeFrameOwnership`) | SemVer `2.1.0` (`PSAwake.psd1`) | RQ-003, RQ-004, RQ-006, CMP-002, CMP-003 |
| INT-004 | Offline Installer & Build Gate Contract | `CMP-004`, `CMP-005` | Maintainers / Operators | `Invoke-Build.ps1` (4 gates -> `PSAwake.BuildResult`); `Install-PSAwake.ps1` (`-Edition`, `-Scope`, `-NoImport`, `-Uninstall`) | Throws on analyzer findings, `< 85%` coverage, or SHA-256 mismatch | Tag `vX.Y.Z` must match `ModuleVersion` | RQ-008, CMP-004, CMP-005, ADR-004 |

## 4. Architecture Decision Records (ADRs)

### ADR-001: Artifact-Driven Federated Handoff Baseline
- **Date:** 2026-12-17 | **Status:** Accepted (`DEC-001` Option A, approved by `mamanakis`)
- **Context:** `PS-Tools` requires auditable multi-role delivery without relying on chat transcripts.
- **Options Considered:**
  1. **Option A (Versioned Markdown Registers + `STD-001` Archive):** Coordinate roles via `project/00`–`08`. *Pros:* Deterministic, chat-free auditability. *Cons:* Requires `REG-001` discipline.
  2. **Option B (Ad-hoc Chat Delegation):** Rely on conversational history alone. *Pros:* Zero setup. *Cons:* Loses traceability across sessions.
- **Recommended Decision:** **Option A.**

### ADR-002: Inline C# `Add-Type` P/Invoke over Precompiled Binaries or Synthetic Input
- **Date:** 2026-12-17 | **Status:** Accepted in Baseline (`PSAwake` v2.1.0)
- **Context:** `PSAwake` must run on both Windows PowerShell 5.1 (`.NET 4.x`) and PowerShell 7+ (`.NET 6/8+`) with zero external binaries and without interfering with RDP/EDR via synthetic keystrokes.
- **Options Considered:**
  1. **Option A (Inline C# `Add-Type` P/Invoke):** Compile `AwakeInterop.PowerManagement` lazily in `Initialize-AwakeInterop`. *Pros:* Zero binary artifacts, dual-edition parity, no EDR/RDP interference. *Cons:* One-time `Add-Type` compilation cost on first call.
  2. **Option B (Precompiled DLL or Synthetic Input):** Ship architecture-specific DLLs or send synthetic keystrokes. *Pros:* No runtime compilation. *Cons:* Binary distribution overhead or RDP/EDR interference.
- **Decision:** **Option A** (`design.md` Sec. 1).

### ADR-003: Thread-Local LIFO `$script:AwakeStacks` with Bitwise-OR Flag Merging & Rollback
- **Date:** 2026-12-17 | **Status:** Accepted & Hardened (`PSAwake` v2.1.0 Audit Patches `#3`–`#4`)
- **Context:** `SetThreadExecutionState` is thread-specific and overwrites per-thread flags on every call, risking lock downgrades across nested calls, concurrent runspaces, external thread locks, or failed merge calls.
- **Options Considered:**
  1. **Option A (Thread-Local `ConcurrentDictionary` Stacks + Bitwise-OR Merging + Merge Rollback):** Key LIFO stacks by managed thread ID (`$script:AwakeStacks` via `Get-AwakeThreadStack`), enforce strict thread/frame ownership (`CrossThreadAwakeExit`, `InvalidAwakeFrameOwnership`), roll back to `PreviousRawState` on merge failure, and scope `OnRemove` cleanup to the executing thread. *Pros:* Safe for concurrent runspaces exiting out of global LIFO order, prevents inner downgrades, and preserves external thread locks. *Cons:* Slightly more state-management logic.
  2. **Option B (Single Module-Global Stack or Stateless Direct Win32 Calls):** Share one `$script:AwakeStack` or call `SetThreadExecutionState` without a stack. *Pros:* Simpler code. *Cons:* Unsafe under concurrent runspaces and risks overwriting outer `-DisplayOn` or external locks.
- **Decision:** **Option A** (`architecture.md` Sec. 3; verified by `PSAwake.Tests.ps1` Describe 4 & 12).

### ADR-004: Single-Quoted Payload Embedding & Isolated `& { ... }` Installer Scope
- **Date:** 2026-12-17 | **Status:** Accepted in Baseline (`PSAwake` v2.1.0)
- **Context:** `PSAwake.psm1` contains `@' ... '@` here-strings, and users invoke installers via `irm | iex`.
- **Options Considered:**
  1. **Option A (Single-Quoted Escaping + `& { ... }` Scope):** Escape single quotes in `Build-PSAwakeInstaller.ps1`, AST-validate output, and wrap `Install-PSAwake.ps1` in `& { ... }`. *Pros:* Immune to here-string collisions and `irm | iex` scope leaks. *Cons:* Requires quote-escaping during build.
  2. **Option B (Here-String Embedding in Caller Scope):** Embed payloads in `@' ... '@` without scope isolation. *Pros:* Simpler template. *Cons:* Breaks on embedded `@'`/`'@` and leaks variables/preferences on `irm | iex`.
- **Decision:** **Option A** (`design.md` Sec. 5.1–5.2).

### ADR-005: Pester Mock Seam Extraction
- **Date:** 2026-12-17 | **Status:** Accepted in Baseline (`PSAwake` v2.1.0)
- **Context:** Pester cannot mock static .NET methods or `[datetimeoffset]::Now` directly.
- **Options Considered:**
  1. **Option A (Dedicated Wrapper Seam Functions):** Isolate Win32 calls and clock reads behind `Initialize-AwakeInterop`, `Invoke-Win32SetExecutionState`, `Invoke-Win32GetSystemExecutionState`, and `Get-AwakeNow`. *Pros:* Deterministic Pester mocking with zero host OS side effects. *Cons:* Adds thin wrapper functions.
  2. **Option B (Inline Static .NET Calls):** Call static .NET/P/Invoke methods directly inside cmdlets. *Pros:* Fewer helper functions. *Cons:* Impossible to unit-test safely without mutating OS power state.
- **Decision:** **Option A** (`design.md` Sec. 3).
