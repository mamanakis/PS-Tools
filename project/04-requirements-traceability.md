# 04 — Requirements, Operational Scenarios, and Traceability Matrix

**Artifact ID:** REQ-001  
**Version:** v0.3  
**Date:** 2026-12-17  
**Primary Owner:** Systems Engineer (`systems-engineer`)  
**Status:** Active — Reconciled with `PSAwake` v2.1.0 & Audit Patches `#2`–`#8`  

---

## 1. Operational Scenarios (CONOPS)
| Scenario ID | Title | Primary Actor(s) | Trigger / Preconditions | Operational Flow Summary | Expected Observable Outcome |
|---|---|---|---|---|---|
| SCN-001 | Initial Workspace Baseline | Operator, `project-manager`, `systems-engineer` | `PS-Tools` initialized. | Populate `00`–`08` using `STD-001` handoffs. | Validator exits `0` (`TC-001`). |
| SCN-002 | Timed & Indefinite Keep-Alive | Windows User | `PSAwake` imported on Windows (`PS 5.1` / `7+`). | Run `Start-Awake` (`-Minutes`, `-Until`, or indefinite) with optional `-DisplayOn`. | Single Win32 lock acquired; restored on completion or `Ctrl+C`. |
| SCN-003 | Scoped Workload Execution | Developer / CI Script | Validated `.ps1`/`.cmd`/`.bat`/`.exe`/`.com` or `ScriptBlock`. | Run `Invoke-WithAwake` (supports nesting & `-WhatIf`). | Workload output & `$LASTEXITCODE` preserved; outer lock never downgraded. |
| SCN-004 | Status & Prompt Inspection | Windows User / `$PROFILE` | Active or inactive session. | Run `Get-AwakeStatus` (`-Quiet` or formatted table/list). | Accurate `PSAwake.Status` + ETS `PromptBadge` without elevation. |
| SCN-005 | Offline Packaging & Quality Gates | Maintainer / CI | Source files in repo root. | Run `Invoke-Build.ps1` and `Build-PSAwakeInstaller.ps1`. | 0 analyzer warnings, `>= 85%` coverage, SHA-256 verified `Install-PSAwake.ps1`. |

## 2. Testable Requirements Baseline
| Req ID | Type (Functional / Quality / Constraint) | Priority (Must / Should / Could) | Requirement Statement ("The system shall...") | Source / Scenario | Verification Method (Test / Analysis / Inspection / Demo) | Acceptance Criteria |
|---|---|---|---|---|---|---|
| RQ-001 | Functional | Must | `PS-Tools` shall maintain valid, traceable artifacts (`GOV-001`–`HND-001`) synced with `REG-001`. | OUT-001, SCN-001 | Inspection & Test | `validate_projectos.py` exits `0` (`TC-001`). |
| RQ-002 | Functional | Must | `PSAwake` shall acquire/query Windows power state lazily via `kernel32.dll!SetThreadExecutionState` and `powrprof.dll!CallNtPowerInformation` without synthetic input or elevation, failing fast on non-Windows (`PlatformNotSupported`). | `FR-01`, `NFR-02`, `NFR-03`, SCN-002 | Test | Pester mocks prove 0 interop calls under `-WhatIf`; non-Windows throws `PlatformNotSupported`. |
| RQ-003 | Functional | Must | `Start-Awake` shall support `Duration` and `Until` parameter sets, acquire Win32 state once, update `Write-Progress`, and restore state in `finally`. | `FR-02`, SCN-002 | Test | `PSAwake.Tests.ps1` Describe 2 & 12 verify 2-call acquire/restore and progress updates. |
| RQ-004 | Functional | Must | `Invoke-WithAwake` shall validate `-FilePath` extensions/paths, preserve pipeline output and `$LASTEXITCODE`, propagate workload errors, and redact raw `ScriptBlock` secrets from transcripts/logs. | `FR-03`, `NFR-04`, SCN-003 | Test | `PSAwake.Tests.ps1` Describe 1, 3, 8, 9 pass. |
| RQ-005 | Functional | Must | `Enter-AwakeState` and `Exit-AwakeState` shall maintain thread-local LIFO stacks (`$script:AwakeStacks` `ConcurrentDictionary`) with bitwise-OR flag merging, merge-failure rollback, strict thread/frame ownership (`CrossThreadAwakeExit`, `InvalidAwakeFrameOwnership`), and thread-scoped `Module.OnRemove` cleanup. | `FR-04`, SCN-003 | Test | `PSAwake.Tests.ps1` Describe 4 & 12 verify nesting, concurrent runspaces, external merge + rollback, ownership errors, and `OnRemove`. |
| RQ-006 | Functional | Must | `Get-AwakeStatus` shall emit `PSAwake.Status` (12 base + 5 ETS properties, `Summary` PropertySet, Table/List views), return current-session-only `[bool]` under `-Quiet` (with `.IsAnyAwake` for OS-wide state), and provide `Register-ArgumentCompleter` tab completion (including `.com`). | `FR-05`, `FR-07`, `FR-08`, SCN-004 | Test & Inspection | `PSAwake.Tests.ps1` Describe 8, 10 & 12 pass; `PSAwake.psd1` has 0 `*` wildcards (`NFR-07`). |
| RQ-007 | Quality | Must | Time parsing (`Resolve-AwakeUntil`) and duration formatting (`Format-AwakeDuration`) shall derive time-only calendar dates in the target timezone (`ConvertTime`) and handle UTC offsets, DST spring-forward gaps (`InvalidDstUntilTime`), DST fall-back jumps, leap years, and non-US cultures deterministically. | `FR-06`, `NFR-01`, SCN-002 | Test | `PSAwake.Tests.ps1` Describe 5–7 & 13 pass across `en-GB`, `fi-FI`, `de-DE`, `ar-SA` and cross-date UTC/MST boundaries. |
| RQ-008 | Quality | Must | `Build-PSAwakeInstaller.ps1`, `Invoke-Build.ps1`, and CI/release workflows shall enforce 46 `PSScriptAnalyzer` rules, `>= 85%` Pester coverage on PS 5.1/7+, transactional `.staging-*`/`.backup-*` SHA-256 installation, isolated `irm \| iex` execution, `contents: read` PR lint, SHA-pinned Actions/modules, and `environment: release` gating. | `FR-09`–`FR-11`, `NFR-05`–`NFR-08`, SCN-005 | Test & Inspection | `Invoke-Build.ps1 -Coverage` passes all 4 gates (`64/64`, `88.7%`) on PS 5.1 & PS 7 (`TC-002`); `WP-003` closes external GitHub `release` environment setup. |

## 3. External Interfaces & Constraints Record
| ID | Category (Interface / Policy / Environment) | Description | Source Artifact | Affected Requirements | Open Questions |
|---|---|---|---|---|---|
| IC-001 | Environment | `PROJECT_INSTRUCTIONS.md` capped at `< 10,000` chars. | GOV-001 | RQ-001 | None |
| IC-002 | Interface | Win32 FFI: `kernel32.dll!SetThreadExecutionState` and `powrprof.dll!CallNtPowerInformation` (`InformationLevel = 16`). | `specification.md` Sec. 1 | RQ-002–RQ-006 | None |
| IC-003 | Environment | Windows OS (`$env:OS -eq 'Windows_NT'`) with dual-edition parity on Windows PowerShell 5.1 (`Desktop`) and PowerShell 7+ (`Core`). | `requirements.md` Sec. 1, `coding-standards.md` Sec. 1 | RQ-002–RQ-008 | None |
| IC-004 | Policy | `PSScriptAnalyzerSettings.psd1` (46 rules, 0 warnings/errors) and `>= 85%` combined Pester coverage. | `coding-standards.md` Sec. 4, 7 | RQ-008 | None |

## 4. Requirements Traceability Matrix (RTM)
| Req ID | Owning Component (`ARC-001`) | Governing ADR (`ARC-001`) | Planned Work Package (`PLN-001`) | Verification Case (`VER-001`) | Verification Status | Trace Tags |
|---|---|---|---|---|---|---|
| RQ-001 | `CMP-001` | `ADR-001` | `WP-001` | `TC-001` | Verified (`TC-001`) | OUT-001, DEC-001, SCN-001, IC-001, INT-001, CHK-001 |
| RQ-002 | `CMP-002` | `ADR-002`, `ADR-005` | `WP-002` | `TC-002` | Verified (PS 5.1 & PS 7) | OUT-002, DEC-002, SCN-002, IC-002, INT-002 |
| RQ-003 | `CMP-002` | `ADR-002`, `ADR-005` | `WP-002` | `TC-002` | Verified (PS 5.1 & PS 7) | OUT-002, SCN-002, INT-003 |
| RQ-004 | `CMP-002` | `ADR-003`, `ADR-005` | `WP-002` | `TC-002` | Verified (PS 5.1 & PS 7) | OUT-002, SCN-003, INT-003 |
| RQ-005 | `CMP-002` | `ADR-003` | `WP-002` | `TC-002` | Verified (PS 5.1 & PS 7) | OUT-002, SCN-003, INT-002 |
| RQ-006 | `CMP-002`, `CMP-003` | `ADR-005` | `WP-002` | `TC-002` | Verified (PS 5.1 & PS 7) | OUT-002, SCN-004, INT-003 |
| RQ-007 | `CMP-002`, `CMP-003` | `ADR-005` | `WP-002` | `TC-002` | Verified (PS 5.1 & PS 7) | OUT-002, SCN-002, IC-003 |
| RQ-008 | `CMP-004`, `CMP-005` | `ADR-004` | `WP-002` | `TC-002` | Verified (PS 5.1 & PS 7) | OUT-002, SCN-005, IC-004, INT-004 |
