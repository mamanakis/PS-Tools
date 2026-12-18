# 03 — Decision, Assumption, and Risk Register

**Artifact ID:** DRL-001  
**Version:** v0.6  
**Date:** 2026-12-18  
**Primary Owner:** Project Manager (`project-manager`)  
**Status:** Active — `DEC-001`/`DEC-002`/`DEC-003` Approved (`mamanakis`)  

---

## 1. Decision Register
| Decision ID | Date | Topic / Conflict | Options & Trade-offs | Recommended Option | Human Decision Owner | Disposition / Status | Linked Artifacts | Trace Tags |
|---|---|---|---|---|---|---|---|---|
| DEC-001 | 2026-12-17 | Approve `PS-Tools` Charter, assign Human Decision Owner, and approve Increment 1 baseline | **Option A:** Approve baseline scope & `ADR-001`. **Option B:** Narrow scope before planning. | **Option A** | `mamanakis` | **Approved — Option A** | GOV-001, PLN-001, VER-001 | OUT-001, ADR-001, DEP-001, WP-001, FND-001 |
| DEC-002 | 2026-12-17 | Confirm `PSAwake` v2.1.0 as the sole Increment 1 deliverable vs. adding new `PS-Tools` utilities | **Option A:** Lock `PSAwake` v2.1.0 as Increment 1 baseline. **Option B:** Add new PowerShell tools to Increment 1. | **Option A** | `mamanakis` | **Approved — Option A** | GOV-001, REQ-001, ARC-001, PLN-001 | OUT-002, DEP-002, WP-002, TC-002 |
| DEC-003 | 2026-12-17 | Branch consolidation (`to-do.md` `#1`: `projectOS/init` -> `main` & stale branch cleanup) and GitHub `release` environment creation (`to-do.md` `#2`) | **Option A:** Merge verified `projectOS/init` into `main`, prune merged `origin/fix/concurrent`, and create protected GitHub `release` environment with required reviewers before tagging. **Option B:** Keep development on `projectOS/init` and defer `main` merge/release setup. | **Option A** | `mamanakis` | **Approved — Option A** | PLN-001, VER-001 | OUT-002, DEP-003, WP-003, RSK-004, FND-004 |

## 2. Assumptions Log
| Assumption ID | Assumption Statement | Originating Role | Validating Role | Validation Method / Evidence Needed | Impact if False | Status |
|---|---|---|---|---|---|---|
| ASM-001 | `PROJECT_INSTRUCTIONS.md` stays below `10,000` characters (`IC-001`). | `project-manager` | `software-test-engineer` | Direct character count (`1,211` chars `< 10,000`). | Compact shared instructions | **Validated** |
| ASM-002 | Existing `PSAwake` v2.1.0 code (including audit patches `#2`–`#8`) and `PSAwake.Tests.ps1` pass `Invoke-Build.ps1` quality gates (`>= 85%` coverage, `0` analyzer warnings). | `project-manager` | `software-test-engineer` | `Invoke-Build.ps1 -Coverage` (`64/64` passed, `88.7%` on `pwsh`; `64/64` passed, `88.7%` on `powershell.exe` 5.1). | Defect remediation (`WP-002`) | **Validated (PS 5.1 & PS 7)** |
| ASM-003 | `project/tools/validate_projectos.py` (`TC-001`) is present in `project/tools/`. | `project-manager` | `software-test-engineer` | `python project/tools/validate_projectos.py --root .` (`checks=5, errors=0, warnings=0`). | Manual `quality-reviewer` audit | **Validated** |

## 3. Risk Register
| Risk ID | Category | Risk Statement | Likelihood | Consequence | Mitigation / Action Plan | Action Owner | Escalation Trigger | Status |
|---|---|---|---|---|---|---|---|---|
| RSK-001 | Scope | If requirements lack testable criteria, downstream planning stalls. | Low | High | Enforce RTM & automated validation (`TC-001` / `TC-002`). | `systems-engineer` | Untestable `RQ-###` row | Mitigated |
| RSK-002 | Governance | Starter templates in `project/04`–`07` drifted from `PSAwake` v2.1.0 specs. | Low | Medium | Reconciled `REQ-001`, `ARC-001`, `PLN-001`, `VER-001` to `v0.3`–`v0.5`. | `project-manager` | Any unmapped `FR-##` or `CMP-###` | **Closed** |
| RSK-003 | Verification | Local Windows PowerShell 5.1 (`powershell.exe`) leg of `Invoke-Build.ps1` has not been executed locally in this session (only `pwsh` 7.x). | Medium | Medium | Run `powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\Invoke-Build.ps1 -Coverage` or verify in CI (`ci.yml`). | `software-test-engineer` | PS 5.1 parity regression | **Closed (`FND-003` Verified)** |
| RSK-004 | Release Operations | `.github/workflows/release.yml` enforces `environment: release`, which requires manual creation with required reviewers in GitHub Settings -> Environments before publishing a tagged release (`to-do.md` `#2`). | Medium | Medium | Track under `WP-003` / `DEC-003` and complete GitHub Environment setup before pushing release tags. | `mamanakis` | Release tag pushed before environment exists | **Closed (`release` env `31250424761` & `v*` tag policy verified)** |
