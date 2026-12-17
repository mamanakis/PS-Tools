# 08 — Persisted Handoff Packages

**Artifact ID:** HND-001  
**Version:** v0.1  
**Date:** 2026-12-16  
**Primary Owner:** Project Manager (`project-manager`) & Originating Federated Roles  
**Status:** Draft  

---

## Handoff Trace Index
| Handoff ID | From Role | To Role | Trace Tags |
|---|---|---|---|
| `SE-001` | `project-manager` | `systems-engineer` | GOV-001, STD-001, DRL-001, REQ-001, OUT-001, RQ-001 |

---

## Handoff Package — `SE-001` (Staged)

**Handoff ID:** SE-001  
**Title:** Define initial requirements and RTM for `<Project Name>`  
**From role:** `project-manager`  
**To role:** `systems-engineer`  
**Date / artifact baseline:** 2026-12-16; `GOV-001` v0.1, `STD-001` v1.0, `DRL-001` v0.1  

### 1. Objective
Define operational scenarios (`SCN-###`), testable requirements (`RQ-###`), constraints (`IC-###`), and RTM for `<Project Name>`.

### 2. Authoritative inputs
| Artifact | Version/date | Relevant section | Purpose |
|---|---|---|---|
| `GOV-001` | v0.1 / 2026-12-16 | Sections 1–2 | Charter outcomes & authority |
| `STD-001` | v1.0 / 2026-12-16 | All | 11-section handoff schema |

### 3. Confirmed facts
- Starter artifacts `00`–`08` are initialized for `<Project Name>`.

### 4. Assumptions to validate
- `ASM-001`: `PROJECT_INSTRUCTIONS.md` stays below `10,000` characters.

### 5. Scope
**Included:** `SCN-###`, `RQ-###`, `IC-###`, and RTM in `REQ-001`.  
**Excluded:** Internal module implementation design and sprint scheduling.

### 6. Required output
Updated `project/04-requirements-traceability.md` (`REQ-001`).

### 7. Acceptance criteria
- Every charter outcome maps to >=1 testable `RQ-###` with pass/fail criteria.

### 8. Constraints
- Respect `GOV-001` non-goals and `IC-001` char cap.

### 9. Risks and dependencies
- `RSK-001` & `DEC-001`.

### 10. Escalation triggers
Escalate if scope is ambiguous or conflicts with charter boundaries.

### 11. Expected next handoff
`software-architect` via `ARCH-001`.
