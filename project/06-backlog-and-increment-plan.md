# 06 — Product Backlog, Dependency Map, and Increment Plan

**Artifact ID:** PLN-001  
**Version:** v0.5  
**Date:** 2026-12-17  
**Primary Owner:** Project Planner (`project-planner`) / Software Engineer (`software-engineer` for Section 4)  
**Status:** Active — `DEC-003` Approved; `WP-003` In Progress  

---

## 1. Increment 1 Strategy
Deliver an audited, traceable `PS-Tools` governance baseline (`WP-001`), a verified `PSAwake` v2.1.0 release baseline including audit hardening patches `#2`–`#8` (`WP-002`), and pre-release branch & GitHub environment hygiene (`WP-003`) before opening Increment 2 feature work.

## 2. Dependency Map & Decision Gates
| Gate / Dependency ID | Upstream Blocker (`DEC-###` / `WP-###` / External) | Blocked Work Package(s) | Required Resolution | Owner | Status |
|---|---|---|---|---|---|
| DEP-001 | `DEC-001` | `WP-001` (Approval) | Human Project Owner (`mamanakis`) approves `PS-Tools` Charter (`GOV-001`) & `ADR-001` (`Option A`). | `mamanakis` | **Closed — Approved** |
| DEP-002 | `DEC-002` | Increment 2 Scope | Human Project Owner (`mamanakis`) confirms `PSAwake` v2.1.0 as sole Increment 1 deliverable (`Option A`). | `mamanakis` | **Closed — Approved** |
| DEP-003 | `DEC-003` | `WP-003` | Human Project Owner (`mamanakis`) approves branch consolidation (`#1`) and configures GitHub `release` environment with required reviewers (`#2`). | `mamanakis` | **Closed — Approved (`DEC-003` Option A)** |

## 3. Prioritized Work Breakdown & Bounded Work Packages
| Work Package ID | Priority | Title | Assigned Role | Traceability | Authoritative Inputs | Bounded Scope (Included / Excluded) | Testable Acceptance Criteria | Status |
|---|---|---|---|---|---|---|---|---|
| WP-001 | P1 | Reconcile `PS-Tools` Planning Gate artifacts (`00`–`08`) | `project-manager`, `systems-engineer`, `software-architect`, `project-planner` | RQ-001, ADR-001, RSK-001, RSK-002 | GOV-001 v0.3, STD-001 v1.0, REQ-001 v0.3, ARC-001 v0.4 | **In:** Populate `00`–`08` and `STD-001` handoff archive. **Out:** Unapproved code changes. | `QR-001` audit completes (`CHK-001`); `IC-001` `< 10,000` chars verified; `TC-001` exits `0`. | **Approved (`TC-001` Verified)** |
| WP-002 | P1 | Verify `PSAwake` v2.1.0 quality gates, audit patches `#2`–`#8`, & offline installer | `software-test-engineer`, `quality-reviewer` | RQ-002–RQ-008, CMP-002–CMP-005, ADR-002–ADR-005, RSK-003 | `coding-standards.md`, `specification.md` v2.1.0, `Invoke-Build.ps1`, `to-do.md` | **In:** Run `Invoke-Build.ps1 -Coverage` on PS 5.1 & PS 7 including concurrent-runspace tests (`#3`) and record gate results in `VER-001`. **Out:** New feature additions to `PSAwake.psm1`. | Gates 1–4 pass (`64/64`, `0` analyzer findings, `>= 85%` coverage, `dist\Install-PSAwake.ps1` built) on PS 5.1 & PS 7 (`TC-002`). | **Verified (PS 5.1 & PS 7)** |
| WP-003 | P1 | Consolidate repository branches (`#1`) & configure GitHub `release` environment (`#2`) | `project-manager`, `security-operations-engineer` | RQ-008, RSK-004, FND-004 | `to-do.md`, `.github/workflows/release.yml`, `DRL-001` v0.5 | **In:** Merge `projectOS/init` into `main` per `DEC-003`, prune merged remote branch `origin/fix/concurrent`, and create GitHub `release` environment with required reviewers. **Out:** Modifying `PSAwake` v2.1.0 runtime code. | `main` reflects verified commit; `release` environment exists under GitHub Settings -> Environments with required reviewers enabled. | **In Progress (`#1` Executing; `#2` Pending GitHub Admin)** |

## 4. Implementation Record (Maintained by `software-engineer`)
| Record ID | Work Package | Changed Files / Modules | Unit-Test Evidence | Contract / Compatibility Impact | Deviations & Known Limitations | Handoff ID | Trace Tags |
|---|---|---|---|---|---|---|---|
| IMP-000 | `WP-001` | `project/00`–`08`, `project/tools/*.py`, `templates/project/*` | `IC-001` (`1,211` chars); `TC-001` passed (`project/tools/validate_projectos.py`) | Conforms to `INT-001` & `STD-001` v1.0 | `TEST-002` complete | `SE-001`, `ARCH-001`, `PLAN-001`, `TEST-002` | WP-001, RQ-001, INT-001, TC-001 |
| IMP-001 | `WP-002` | `PSAwake.psm1`, `PSAwake.psd1`, `PSAwake.Types.ps1xml`, `PSAwake.Format.ps1xml`, `Build-PSAwakeInstaller.ps1`, `Invoke-Build.ps1` | `Invoke-Build.ps1 -Coverage` (`60/60` passed, `88.3%` on `pwsh`, `88.4%` on `powershell.exe` 5.1) | Conforms to `INT-002`–`INT-004` (`v2.1.0`) | None (`FND-003` closed) | `TEST-001`, `QR-001`, `TEST-002` | WP-002, RQ-002–RQ-008, TC-002 |
| IMP-002 | `WP-002` | `.github/workflows/ci.yml`, `.github/workflows/release.yml`, `PSAwake.psm1`, `PSAwake.Tests.ps1`, `Build-PSAwakeInstaller.ps1` (commit `6841cc4` — audit patches `#2`–`#8` + concurrent-runspace tests) | `Invoke-Build.ps1 -Coverage` (`64/64` passed, `88.7%` on `pwsh`; `64/64` passed, `88.7%` on `powershell.exe` 5.1; `0` warnings) | Hardens `INT-002`–`INT-004`; adds `CrossThreadAwakeExit` & `InvalidAwakeFrameOwnership`; aligns `-Quiet` to current session | External GitHub `release` environment & branch merge tracked in `WP-003` | `TEST-003` | WP-002, RQ-005–RQ-008, ADR-003, TC-002 |
