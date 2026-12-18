# 08 — Persisted Handoff Packages

**Artifact ID:** HND-001  
**Version:** v0.7  
**Date:** 2026-12-18  
**Primary Owner:** Project Manager (`project-manager`) & Originating Federated Roles  
**Status:** Active — `WP-003` Complete; `WP-004` In Progress  

---

## Handoff Trace Index
| Handoff ID | From Role | To Role | Trace Tags |
|---|---|---|---|
| `SE-001` | `project-manager` | `systems-engineer` | GOV-001, STD-001, DRL-001, REQ-001, OUT-001, RQ-001–RQ-008 |
| `ARCH-001` | `project-manager` | `software-architect` | ARC-001, CMP-001–CMP-005, ADR-001–ADR-005 |
| `TEST-001` | `project-manager` | `software-test-engineer` | VER-001, TC-002, ASM-002, RSK-003 |
| `PLAN-001` | `systems-engineer`, `software-architect` | `project-planner` | PLN-001, DEP-001, DEP-002, WP-001, WP-002 |
| `QR-001` | `project-planner`, `software-test-engineer` | `quality-reviewer` | VER-001, CHK-001, CHK-002, FND-001–FND-003 |
| `PM-001` | `quality-reviewer` | `project-manager` (`mamanakis`) | DEC-001, DEC-002, ADR-001, FND-001 |
| `TEST-002` | `project-manager` | `software-test-engineer` | TC-001, TC-002, ASM-003, FND-002, FND-003 |
| `PLAN-002` | `project-manager` | `project-planner` | PLN-001, WP-003, DEP-003, IMP-002, RSK-004 |
| `TEST-003` | `project-manager` | `software-test-engineer` | TC-001, TC-002, IMP-002, ASM-002 |
| `PM-002` | `project-planner` | `project-manager` (`mamanakis`) | DEC-003, DEP-003, WP-003, RSK-004, FND-004 |
| `PM-003` | `project-planner` | `project-manager` (`mamanakis`) | WP-004, RQ-008, RSK-004, FND-004 |

---

## Handoff Package — `SE-001` (Completed)

**Handoff ID:** SE-001  
**Title:** Define initial requirements and RTM for `PS-Tools`  
**From role:** `project-manager`  
**To role:** `systems-engineer`  
**Date / artifact baseline:** 2026-12-17; `GOV-001` v0.1, `STD-001` v1.0, `DRL-001` v0.1  

### 1. Objective
Define operational scenarios (`SCN-###`), testable requirements (`RQ-###`), constraints (`IC-###`), and RTM for `PS-Tools`.

### 2. Authoritative inputs
| Artifact | Version/date | Relevant section | Purpose |
|---|---|---|---|
| `GOV-001` | v0.1 / 2026-12-17 | Sections 1–2 | Charter outcomes & authority |
| `STD-001` | v1.0 / 2026-12-17 | All | 11-section handoff schema |

### 3. Confirmed facts
- Starter artifacts `00`–`08` are initialized for `PS-Tools`.

### 4. Assumptions to validate
- `ASM-001`: `PROJECT_INSTRUCTIONS.md` stays below `10,000` characters.

### 5. Scope
**Included:** `SCN-###`, `RQ-###`, `IC-###`, and RTM in `REQ-001` v0.2.  
**Excluded:** Internal module implementation design and sprint scheduling.

### 6. Required output
Updated `project/04-requirements-traceability.md` (`REQ-001` v0.2) and handoff `ARCH-001`.

### 7. Acceptance criteria
- Every charter outcome maps to >=1 testable `RQ-###` with pass/fail criteria.

### 8. Constraints
- Respect `GOV-001` non-goals and `IC-001` char cap.

### 9. Risks and dependencies
- `RSK-001` & `DEC-001`.

### 10. Escalation triggers
Escalate if scope is ambiguous or conflicts with charter boundaries.

### 11. Expected next handoff
`software-architect` via `ARCH-001` (Completed in `REQ-001` v0.2 / `ARC-001` v0.2).

---

## Handoff Package — `ARCH-001` (Completed)

**Handoff ID:** ARCH-001  
**Title:** Reconcile `ARC-001` with `PSAwake` v2.1.0 architecture & ADRs  
**From role:** `project-manager`  
**To role:** `software-architect`  
**Date / artifact baseline:** 2026-12-17; `REQ-001` v0.2, `architecture.md`, `design.md`  

### 1. Objective
Populate `CMP-001`–`CMP-005`, `INT-001`–`INT-004`, and `ADR-001`–`ADR-005` in `ARC-001` v0.2.

### 2. Authoritative inputs
| Artifact | Version/date | Relevant section | Purpose |
|---|---|---|---|
| `REQ-001` | v0.2 / 2026-12-17 | Sections 2–4 | `RQ-001`–`RQ-008` |
| `architecture.md` | Current | Sections 1–6 | Component & FFI boundaries |

### 3. Confirmed facts
- `PSAwake` v2.1.0 uses inline `Add-Type` Win32 P/Invoke and a LIFO `$script:AwakeStack`.

### 4. Assumptions to validate
- None beyond `REQ-001` v0.2.

### 5. Scope
**Included:** Component ownership, contracts, and ADRs in `project/05-architecture-contracts.md`.  
**Excluded:** Runtime code edits.

### 6. Required output
`project/05-architecture-contracts.md` (`ARC-001` v0.2) — **Completed**.

### 7. Acceptance criteria
- Every `RQ-001`–`RQ-008` maps to an owning `CMP-###` and governing `ADR-###`.

### 8. Constraints
- Respect `coding-standards.md` dual-edition parity (PS 5.1 + 7+).

### 9. Risks and dependencies
- `RSK-002`.

### 10. Escalation triggers
Escalate if architectural boundaries conflict with `specification.md` v2.1.0.

### 11. Expected next handoff
`project-planner` via `PLAN-001` (Completed).

---

## Handoff Package — `TEST-001` (Completed)

**Handoff ID:** TEST-001  
**Title:** Execute `Invoke-Build.ps1 -Coverage` and record `VER-001` evidence  
**From role:** `project-manager`  
**To role:** `software-test-engineer`  
**Date / artifact baseline:** 2026-12-17; `DRL-001` v0.2, `coding-standards.md`  

### 1. Objective
Establish objective runtime verification evidence for `PSAwake` v2.1.0 by running `Invoke-Build.ps1 -Coverage` and recording results in `VER-001` v0.2.

### 2. Authoritative inputs
| Artifact | Version/date | Relevant section | Purpose |
|---|---|---|---|
| `DRL-001` | v0.2 / 2026-12-17 | Sections 2–3 | `ASM-002`, `RSK-003` |
| `coding-standards.md` | Current | Sections 4, 7 | 46-rule analyzer & `>= 85%` coverage target |

### 3. Confirmed facts
- `Invoke-Build.ps1 -Coverage` passed all 4 gates on `pwsh` (`60/60` tests, `88.3%` coverage, `0` warnings, `54.7 KB` installer).

### 4. Assumptions to validate
- `ASM-002`: Validated on `pwsh`; Windows PowerShell 5.1 leg tracked in `FND-003`.

### 5. Scope
**Included:** Executing `Invoke-Build.ps1 -Coverage` and recording `TC-002` in `VER-001`.  
**Excluded:** Modifying production code.

### 6. Required output
`project/07-verification-evidence.md` (`VER-001` v0.2) — **Completed**.

### 7. Acceptance criteria
- Objective counts for Manifest/XML, `PSScriptAnalyzer`, `Pester` pass/fail + coverage %, and installer build.

### 8. Constraints
- Do not mutate host OS power state.

### 9. Risks and dependencies
- `RSK-003`, `ASM-002`.

### 10. Escalation triggers
Escalate if analyzer findings > 0, tests fail, or coverage < 85%.

### 11. Expected next handoff
`quality-reviewer` via `QR-001` (Completed).

---

## Handoff Package — `PLAN-001` (Completed)

**Handoff ID:** PLAN-001  
**Title:** Populate Increment 1 backlog, dependency gates & `WP-002`  
**From role:** `systems-engineer`, `software-architect`  
**To role:** `project-planner`  
**Date / artifact baseline:** 2026-12-17; `GOV-001` v0.2, `REQ-001` v0.2, `ARC-001` v0.2  

### 1. Objective
Update `project/06-backlog-and-increment-plan.md` (`PLN-001` v0.2) with `WP-001`, `WP-002`, `DEP-001`, and `DEP-002`.

### 2. Authoritative inputs
| Artifact | Version/date | Relevant section | Purpose |
|---|---|---|---|
| `REQ-001` | v0.2 / 2026-12-17 | Sections 2, 4 | `RQ-001`–`RQ-008` & RTM |
| `ARC-001` | v0.2 / 2026-12-17 | Sections 2–4 | `CMP-001`–`CMP-005` |

### 3. Confirmed facts
- `REQ-001` v0.2 and `ARC-001` v0.2 are reconciled with `PSAwake` v2.1.0.

### 4. Assumptions to validate
- `DEC-001` and `DEC-002` will be dispositioned by the Human Project Owner.

### 5. Scope
**Included:** Increment 1 dependency map and bounded work packages in `PLN-001` v0.2.  
**Excluded:** Approving `DEC-001` / `DEC-002`.

### 6. Required output
`project/06-backlog-and-increment-plan.md` (`PLN-001` v0.2) — **Completed**.

### 7. Acceptance criteria
- Every `RQ-001`–`RQ-008` maps to a bounded `WP-###` with testable acceptance criteria.

### 8. Constraints
- Respect `DEP-001` (`DEC-001`) and `DEP-002` (`DEC-002`).

### 9. Risks and dependencies
- `RSK-002`, `RSK-003`, `DEC-001`, `DEC-002`.

### 10. Escalation triggers
Escalate if `TEST-001` reveals failing gates.

### 11. Expected next handoff
`quality-reviewer` via `QR-001` (Completed).

---

## Handoff Package — `QR-001` (Completed)

**Handoff ID:** QR-001  
**Title:** Independent audit of Planning Gate (`CHK-001`) & Baseline Gate (`CHK-002`)  
**From role:** `project-planner`, `software-test-engineer`  
**To role:** `quality-reviewer`  
**Date / artifact baseline:** 2026-12-17; `GOV-001` v0.2, `REQ-001` v0.2, `ARC-001` v0.2, `PLN-001` v0.2, `VER-001` v0.2  

### 1. Objective
Audit cross-artifact traceability and verification evidence, record `FND-001`–`FND-003` and `CHK-001`–`CHK-002` in `VER-001` v0.3, and issue a Readiness Recommendation.

### 2. Authoritative inputs
| Artifact | Version/date | Relevant section | Purpose |
|---|---|---|---|
| `GOV-001`–`VER-001` | v0.2 / 2026-12-17 | All | Cross-artifact consistency & evidence audit |

### 3. Confirmed facts
- `TC-002` passed all 4 gates on `pwsh` (`88.3%` coverage); `IC-001` (`1,211` chars) passed.

### 4. Assumptions to validate
- `ASM-003` (`tools/validate_projectos.py` missing) and `RSK-003` (PS 5.1 local run).

### 5. Scope
**Included:** Sections 2–3 of `VER-001` v0.3 and `PM-001` handoff.  
**Excluded:** Approving `DEC-001` / `DEC-002`.

### 6. Required output
`project/07-verification-evidence.md` (`VER-001` v0.3) and `PM-001` — **Completed**.

### 7. Acceptance criteria
- Every gap classified by consequence, category, owner, and corrective action.

### 8. Constraints
- Maintain strict separation between audit recommendation (`Conditional`) and human approval.

### 9. Risks and dependencies
- `FND-001`, `FND-002`, `FND-003`.

### 10. Escalation triggers
Escalate to Project Owner if binding decisions are required to proceed.

### 11. Expected next handoff
`project-manager` & Human Project Owner via `PM-001`.

---

## Handoff Package — `PM-001` (Completed)

**Handoff ID:** PM-001  
**Title:** Project Owner Decision Brief for `DEC-001` & `DEC-002`  
**From role:** `quality-reviewer`  
**To role:** `project-manager` (for Human Project Owner disposition)  
**Date / artifact baseline:** 2026-12-17; `GOV-001` v0.2, `DRL-001` v0.2, `PLN-001` v0.2, `VER-001` v0.3  

### 1. Objective
Obtain binding Human Project Owner dispositions on **`DEC-001`** (Charter, Decision Owner assignment, Increment 1 baseline) and **`DEC-002`** (confirming `PSAwake` v2.1.0 as the sole Increment 1 deliverable), plus guidance on **`ASM-003` / `FND-002`** (`tools/validate_projectos.py`).

### 2. Authoritative inputs
| Artifact | Version/date | Relevant section | Purpose |
|---|---|---|---|
| `GOV-001` | v0.2 / 2026-12-17 | Sections 1–2 | Charter outcomes (`OUT-001`, `OUT-002`) & `TBD` Decision Owner |
| `DRL-001` | v0.2 / 2026-12-17 | Sections 1–3 | `DEC-001`, `DEC-002`, `ASM-003`, `RSK-003` |
| `VER-001` | v0.3 / 2026-12-17 | Sections 1–3 | `TC-002` evidence, `FND-001`–`FND-003`, `Conditional` readiness |

### 3. Confirmed facts
- `PSAwake` v2.1.0 passed all 4 `Invoke-Build.ps1 -Coverage` gates on `pwsh` (`60/60` tests, `88.3%` coverage, `0` analyzer warnings, `dist\Install-PSAwake.ps1` built).
- `PROJECT_INSTRUCTIONS.md` is `1,211` chars (`< 10,000` limit).

### 4. Assumptions to validate
- `ASM-003`: Whether `tools/validate_projectos.py` exists externally or should be waived/replaced.

### 5. Scope
**Included:** Recording Human Project Owner decisions for `DEC-001`, `DEC-002`, and `ASM-003` in `GOV-001` and `DRL-001`.  
**Excluded:** Starting Increment 2 implementation before `DEC-001` / `DEC-002` sign-off.

### 6. Required output
Updated `GOV-001` and `DRL-001` with named Human Decision Owner and recorded dispositions (`Approved` / `Rejected` / `Deferred`).

### 7. Acceptance criteria
- `DEC-001` and `DEC-002` have non-`TBD` Human Decision Owner and explicit disposition; `DEP-001` and `DEP-002` updated accordingly.

### 8. Constraints
- No role may self-approve `DEC-001` or `DEC-002` on behalf of the Human Project Owner.

### 9. Risks and dependencies
- `FND-001`, `FND-002`, `FND-003` (`RSK-003`).

### 10. Escalation triggers
Escalate if Project Owner selects Option B for `DEC-002` (adding new tools to Increment 1), which requires re-opening `SE-001` and `PLAN-001`.

### 11. Expected next handoff
`software-test-engineer` via `TEST-002` (Completed in `GOV-001` v0.3, `DRL-001` v0.3, `ARC-001` v0.3).

---

## Handoff Package — `TEST-002` (Completed)

**Handoff ID:** TEST-002  
**Title:** Execute `project/tools/validate_projectos.py` (`TC-001`) and local PS 5.1 `TC-002`  
**From role:** `project-manager`  
**To role:** `software-test-engineer`  
**Date / artifact baseline:** 2026-12-17; `GOV-001` v0.3, `DRL-001` v0.3, `VER-001` v0.4  

### 1. Objective
Execute `project/tools/validate_projectos.py` (`TC-001`) to close `ASM-003` / `FND-002` and run the local Windows PowerShell 5.1 leg of `Invoke-Build.ps1 -Coverage` (`TC-002` / `FND-003`), recording results in `VER-001`.

### 2. Authoritative inputs
| Artifact | Version/date | Relevant section | Purpose |
|---|---|---|---|
| `GOV-001` | v0.3 / 2026-12-17 | Sections 1–2 | Approved charter & owner (`mamanakis`) |
| `VER-001` | v0.4 / 2026-12-17 | Sections 1–3 | `TC-001`, `TC-002`, `FND-002`, `FND-003` |

### 3. Confirmed facts
- `mamanakis` approved `DEC-001` Option A, `ADR-001` Option A, and `DEC-002` Option A.
- `project/tools/validate_projectos.py` has been added to the repository.

### 4. Assumptions to validate
- `ASM-003`: `project/tools/validate_projectos.py` exits `0` with `0` errors across `project/00`–`08`.

### 5. Scope
**Included:** Running `TC-001` and local PS 5.1 `TC-002`, and updating `VER-001` / `DRL-001`.  
**Excluded:** Modifying `PSAwake` runtime code or starting Increment 2 features.

### 6. Required output
Updated `project/07-verification-evidence.md` (`VER-001` v0.4) with `TC-001` and PS 5.1 `TC-002` observed evidence — **Completed**.

### 7. Acceptance criteria
- `python project/tools/validate_projectos.py --root .` exits `0`.

### 8. Constraints
- Stay inside the working directory; do not mutate host OS power state.

### 9. Risks and dependencies
- `RSK-003` / `FND-003` (PS 5.1 local parity check).

### 10. Escalation triggers
Escalate to `project-manager` or `mamanakis` if `validate_projectos.py` reports schema/traceability errors or PS 5.1 tests fail.

### 11. Expected next handoff
`project-planner` (`PLAN-002`) for Increment 2 planning once `TC-001` passes.

---

## Handoff Package — `PLAN-002` (Completed)

**Handoff ID:** PLAN-002  
**Title:** Reconcile `to-do.md` audit patches `#2`–`#8` & stage `WP-003` release hygiene  
**From role:** `project-manager`  
**To role:** `project-planner`  
**Date / artifact baseline:** 2026-12-17; `GOV-001` v0.3, `PLN-001` v0.3, `VER-001` v0.4, `to-do.md`  

### 1. Objective
Reconcile `PLN-001` with merged audit remediation patches `#2`–`#8` (`IMP-002`) and stage bounded work package `WP-003` + `DEP-003` for the remaining `to-do.md` items (`#1` branch consolidation and `#2` GitHub `release` environment creation).

### 2. Authoritative inputs
| Artifact | Version/date | Relevant section | Purpose |
|---|---|---|---|
| `GOV-001` | v0.3 / 2026-12-17 | Sections 1–2 | Approved Increment 1 outcomes & owner (`mamanakis`) |
| `PLN-001` | v0.3 / 2026-12-17 | Sections 1–4 | Current backlog & implementation baseline |
| `to-do.md` | 2026-12-17 | All | Audit patches `#2`–`#8` & open release/branch tasks |

### 3. Confirmed facts
- Commit `6841cc4` merged `origin/fix/concurrent` into `projectOS/init` with patches `#2`–`#8` and the concurrent-runspace Pester test block (`#3`).
- `to-do.md` items `#1` (branch consolidation) and `#2` (GitHub `release` environment) remain open human/admin actions.

### 4. Assumptions to validate
- `ASM-002`: Merged audit patches pass all 4 `Invoke-Build.ps1 -Coverage` gates on both PS 5.1 and PS 7.

### 5. Scope
**Included:** Recording `IMP-002`, `DEP-003`, and `WP-003` in `PLN-001` v0.4.  
**Excluded:** Running `git push` / `git merge` into `main` or modifying GitHub repository settings without `DEC-003` approval.

### 6. Required output
Updated `project/06-backlog-and-increment-plan.md` (`PLN-001` v0.4) — **Completed**.

### 7. Acceptance criteria
- `python project/tools/validate_projectos.py --root .` exits `0`.
- `WP-003` has bounded In/Out scope and testable acceptance criteria.

### 8. Constraints
- Preserve `PSAwake` v2.1.0 runtime and public cmdlet contracts (`INT-002`–`INT-004`).

### 9. Risks and dependencies
- `DEP-003` / `DEC-003` / `RSK-004`.

### 10. Escalation triggers
Escalate to `project-manager` and `mamanakis` if audit patches introduce regressions on PS 5.1 or PS 7.

### 11. Expected next handoff
`software-test-engineer` (`TEST-003`) for dual-edition re-verification and `project-manager` (`PM-002`) for `DEC-003` disposition.

---

## Handoff Package — `TEST-003` (Completed)

**Handoff ID:** TEST-003  
**Title:** Re-verify `TC-001` & PS 5.1/7 `TC-002` after concurrent-runspace & audit patch merge  
**From role:** `project-manager`  
**To role:** `software-test-engineer`  
**Date / artifact baseline:** 2026-12-17; `REQ-001` v0.3, `ARC-001` v0.4, `PLN-001` v0.4  

### 1. Objective
Verify that `PSAwake` v2.1.0 with merged audit patches `#2`–`#8` and the concurrent-runspace Pester test block passes `Invoke-Build.ps1 -Coverage` on both `pwsh` and `powershell.exe` 5.1 (`TC-002`) and that reconciled governance artifacts pass `validate_projectos.py` (`TC-001`).

### 2. Authoritative inputs
| Artifact | Version/date | Relevant section | Purpose |
|---|---|---|---|
| `REQ-001` | v0.3 / 2026-12-17 | Sections 2, 4 | Updated `RQ-005`–`RQ-008` |
| `ARC-001` | v0.4 / 2026-12-17 | Sections 2–4 | Hardened `ADR-003` & `CMP-002`–`CMP-005` |

### 3. Confirmed facts
- `pwsh` passed all 4 gates: `64/64` tests, `88.7%` coverage, `0` warnings, `58.8 KB` installer.
- `powershell.exe` (5.1) passed all 4 gates: `64/64` tests, `88.7%` coverage, `0` warnings, `58.8 KB` installer.

### 4. Assumptions to validate
- `ASM-002` re-validated after commit `6841cc4`.

### 5. Scope
**Included:** Executing `TC-001` and dual-edition `TC-002`, and recording results in `VER-001` v0.5.  
**Excluded:** Modifying `PSAwake` runtime code or pushing branches to GitHub.

### 6. Required output
Updated `project/07-verification-evidence.md` (`VER-001` v0.5) — **Completed**.

### 7. Acceptance criteria
- `validate_projectos.py` exits `0` (`errors=0, warnings=0`).
- `Invoke-Build.ps1 -Coverage` passes Gates 1–4 with `0` warnings and `>= 85%` coverage on both PS 5.1 and PS 7.

### 8. Constraints
- Do not mutate host OS power state.

### 9. Risks and dependencies
- `RSK-004` / `FND-004` (open release environment & branch consolidation).

### 10. Escalation triggers
Escalate if any concurrent-runspace test flakes or fails under PS 5.1 or PS 7.

### 11. Expected next handoff
`project-manager` (`PM-002`) for `DEC-003` disposition by `mamanakis`.

---

## Handoff Package — `PM-002` (Completed)

**Handoff ID:** PM-002  
**Title:** Execute `DEC-003` / `WP-003` (`to-do.md` `#1` branch merge & `#2` GitHub `release` environment)  
**From role:** `project-planner`  
**To role:** `project-manager` (`mamanakis`)  
**Date / artifact baseline:** 2026-12-17; `DRL-001` v0.5, `PLN-001` v0.5, `VER-001` v0.6  

### 1. Objective
Obtain binding Human Project Owner (`mamanakis`) disposition on **`DEC-003`** to execute **`WP-003`**: (1) consolidate verified branch `projectOS/init` into `main` and prune merged `origin/fix/concurrent` (`to-do.md` `#1`), and (2) create the protected GitHub `release` environment with required reviewers under Settings -> Environments (`to-do.md` `#2`).

### 2. Authoritative inputs
| Artifact | Version/date | Relevant section | Purpose |
|---|---|---|---|
| `DRL-001` | v0.4 / 2026-12-17 | Sections 1, 3 | `DEC-003` options & `RSK-004` |
| `PLN-001` | v0.4 / 2026-12-17 | Sections 2–4 | `DEP-003`, `WP-003`, `IMP-002` |
| `VER-001` | v0.5 / 2026-12-17 | Sections 1–3 | Verified `64/64` (`88.7%`) PS 5.1/7 evidence & `FND-004` |

### 3. Confirmed facts
- `mamanakis` approved **`DEC-003` (Option A)** to execute `WP-003`.
- All code and test items from `to-do.md` (patches `#2`–`#8` and `#3` concurrent-runspace Pester tests) are merged and verified on both PS 5.1 and PS 7 (`64/64`, `88.7%` coverage, `0` warnings).
- `.github/workflows/release.yml` already specifies `environment: release`; `gh auth status` returned `403 Forbidden` (invalid keyring token), so `#2` requires `gh auth refresh` or manual setup in GitHub Settings -> Environments.

### 4. Assumptions to validate
- `mamanakis` has GitHub repository administrator permissions to create the `release` environment and merge into `main`.

### 5. Scope
**Included:** Recording `mamanakis` disposition on `DEC-003` and executing `WP-003` (branch consolidation + GitHub `release` environment creation).  
**Excluded:** Unapproved `git push` / `git tag` operations or Increment 2 feature implementation.

### 6. Required output
Updated `DRL-001` (`DEC-003` disposition, `RSK-004` closed), `PLN-001` (`DEP-003` & `WP-003` closed), and `VER-001` (`FND-004` closed).

### 7. Acceptance criteria
- `DEC-003` disposition recorded by `mamanakis`.
- `main` branch contains the verified `PSAwake` v2.1.0 + `projectOS` baseline and GitHub `release` environment has required reviewers configured.

### 8. Constraints
- No automated role may push to `main`, create release tags, or alter GitHub repository settings without explicit human approval.

### 9. Risks and dependencies
- `RSK-004`, `DEP-003`, `FND-004`.

### 10. Escalation triggers
Escalate to `mamanakis` if merge conflicts arise with `origin/no-display-line-when-not-awake` or if branch protection rules block fast-forward merge to `main`.

### 11. Expected next handoff
`project-manager` (`PM-003`) for `WP-004` (`v2.2.0` version bump and clean release staging branch).

---

## Handoff Package — `PM-003` (In Progress — Current)

**Handoff ID:** PM-003  
**Title:** Execute `WP-004` (`PSAwake` `v2.2.0` bump, gate verification, & clean release staging branch)  
**From role:** `project-planner`  
**To role:** `project-manager` (`mamanakis`)  
**Date / artifact baseline:** 2026-12-18; `DRL-001` v0.6, `PLN-001` v0.6, `VER-001` v0.7  

### 1. Objective
Complete `to-do.md` `#4` (`WP-004`): bump `PSAwake` to `2.2.0`, verify `validate_projectos.py` and `Invoke-Build.ps1 -Coverage`, delete `no-display-line-when-not-awake` and `projectOS/init`, and create a clean release staging branch without `project/`.

### 2. Authoritative inputs
| Artifact | Version/date | Relevant section | Purpose |
|---|---|---|---|
| `PLN-001` | v0.6 / 2026-12-18 | Section 3 | `WP-004` bounded scope & acceptance criteria |
| `to-do.md` | 2026-12-18 | `#4` | Release prep & branch cleanup checklist |
| `ghEvidence.tmp.md` | 2026-12-18 | All | Confirmed `main` ruleset & `release` environment |

### 3. Confirmed facts
- `WP-003` (`to-do.md` `#1` and `#2`) is complete (`ghEvidence.tmp.md`).
- `PSAwake.psd1` still declares `2.1.0` and must be added to chat before editing.

### 4. Assumptions to validate
- `ASM-002`: `PSAwake` v2.2.0 passes all 4 `Invoke-Build.ps1 -Coverage` gates on PS 5.1 and PS 7.

### 5. Scope
**Included:** Version bump to `2.2.0` in `PSAwake.psd1`, `PSAwake.Tests.ps1`, and `CHANGELOG.md`; gate verification; stale branch deletion; clean release staging branch without `project/`.  
**Excluded:** New runtime feature changes to `PSAwake.psm1`.

### 6. Required output
Updated `PSAwake.psd1` (`2.2.0`), `PSAwake.Tests.ps1`, `CHANGELOG.md`, verified `TC-001`/`TC-002`, and clean release staging branch.

### 7. Acceptance criteria
- `validate_projectos.py` exits `0` (`errors=0, warnings=0`).
- `Invoke-Build.ps1 -Coverage` passes Gates 1–4 on `2.2.0`.

### 8. Constraints
- Respect `main` branch ruleset `29454451` and `release` environment `v*` tag policy.

### 9. Risks and dependencies
- `PSAwake.psd1` must be added to the chat to propose the `2.2.0` edit.

### 10. Escalation triggers
Escalate to `mamanakis` if `Invoke-Build.ps1 -Coverage` fails or branch protection blocks cleanup.

### 11. Expected next handoff
`project-planner` (`PLAN-003`) for Increment 2 planning once `v2.2.0` is released.
