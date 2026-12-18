# 02 — Artifact Register

**Artifact ID:** REG-001  
**Version:** v0.7  
**Date:** 2026-12-18  
**Primary Owner:** Project Manager (`project-manager`)  
**Status:** Active — `WP-003` Complete; `WP-004` In Progress  

---

## 1. Canonical Project Artifacts
| Artifact ID | Canonical Artifact | File Path | Primary Owner | Key Consumers | Current Version | Status |
|---|---|---|---|---|---|---|
| GOV-001 | Project Charter & Governance | `project/00-project-governance.md` | `project-manager` | All roles | v0.3 | Active (Approved by `mamanakis`) |
| STD-001 | Handoff Standard | `project/01-handoff-standard.md` | `project-manager` | All roles | v1.0 | Baseline |
| REG-001 | Artifact Register & Ledger | `project/02-artifact-register.md` | `project-manager` | All roles | v0.7 | Active |
| DRL-001 | Decision, Assumption & Risk Log | `project/03-decision-risk-log.md` | `project-manager` | All roles | v0.6 | Active (`RSK-004` Closed) |
| REQ-001 | Requirements & Traceability Matrix | `project/04-requirements-traceability.md` | `systems-engineer` | Tech & Review roles | v0.3 | Active (Reconciled w/ Patches `#2`–`#8`) |
| ARC-001 | Architecture, Contracts & ADRs | `project/05-architecture-contracts.md` | `software-architect` | Delivery & Test roles | v0.4 | Active (`ADR-003` Hardened) |
| PLN-001 | Backlog, Gates & Implementation | `project/06-backlog-and-increment-plan.md` | `project-planner` | All delivery roles | v0.6 | Active (`WP-003` Complete; `WP-004` In Progress) |
| VER-001 | Verification Evidence & Findings | `project/07-verification-evidence.md` | `software-test-engineer` | Owner, `quality-reviewer` | v0.7 | Approved (`64/64`, `88.7%` Verified; `FND-004` Closed) |
| HND-001 | Persisted Handoff Archive | `project/08-handoff-packages.md` | `project-manager` | All roles | v0.7 | Active |

## 2. Active Handoff Ledger
> **Next Responsible Role:** **`project-manager`** (`PM-003` — Execute `WP-004`: bump `PSAwake.psd1` to `2.2.0`, verify gates, prune stale branches, and create clean release staging branch).

| Handoff ID | Title | From Role | To Role | Baseline Used | Status | Resulting Artifact Version | Trace Tags |
|---|---|---|---|---|---|---|---|
| `SE-001` | Reconcile requirements & RTM with `PSAwake` v2.1.0 | `project-manager` | `systems-engineer` | GOV-001 v0.2, `requirements.md` v2.1.0 | **Complete** | REQ-001 v0.2 | GOV-001, REQ-001, OUT-001, RQ-001–RQ-008 |
| `ARCH-001` | Reconcile architecture, contracts & ADRs with `PSAwake` v2.1.0 | `project-manager` | `software-architect` | REQ-001 v0.2, `architecture.md` | **Complete** | ARC-001 v0.2 | ARC-001, CMP-001–CMP-005, ADR-001–ADR-005 |
| `TEST-001` | Execute `Invoke-Build.ps1 -Coverage` & record `VER-001` evidence | `project-manager` | `software-test-engineer` | DRL-001 v0.2, `coding-standards.md` | **Complete (PS 7)** | VER-001 v0.2 | VER-001, TC-002, ASM-002, RSK-003 |
| `PLAN-001` | Populate Increment 1 backlog, dependency gates & `WP-002` | `systems-engineer`, `software-architect` | `project-planner` | REQ-001 v0.2, ARC-001 v0.2 | **Complete** | PLN-001 v0.2 | PLN-001, DEP-001, DEP-002, WP-001, WP-002 |
| `QR-001` | Audit Planning Gate (`CHK-001`) & Baseline Gate (`CHK-002`) | `project-planner`, `software-test-engineer` | `quality-reviewer` | GOV-001 v0.2, REQ-001 v0.2, ARC-001 v0.2, PLN-001 v0.2, VER-001 v0.2 | **Complete (Conditional)** | VER-001 v0.3 | CHK-001, CHK-002, FND-001–FND-003 |
| `PM-001` | Present Human Decision Brief for `DEC-001` & `DEC-002` | `quality-reviewer` | `project-manager` (`mamanakis`) | VER-001 v0.3, DRL-001 v0.2 | **Complete** | GOV-001 v0.3, DRL-001 v0.3 | DEC-001, DEC-002, ADR-001, FND-001 |
| `TEST-002` | Run `project/tools/validate_projectos.py` (`TC-001`) & PS 5.1 `TC-002` | `project-manager` | `software-test-engineer` | GOV-001 v0.3, DRL-001 v0.3, VER-001 v0.4 | **Complete (PS 5.1 & PS 7)** | VER-001 v0.4 | TC-001, TC-002, ASM-003, FND-002, FND-003 |
| `PLAN-002` | Reconcile `to-do.md` audit patches `#2`–`#8` & stage `WP-003` release hygiene | `project-manager` | `project-planner` | PLN-001 v0.3, VER-001 v0.4, `to-do.md` | **Complete** | PLN-001 v0.4 | PLN-001, WP-003, DEP-003, IMP-002, RSK-004 |
| `TEST-003` | Re-verify `TC-001` & PS 5.1/7 `TC-002` after concurrent-runspace & audit patch merge | `project-manager` | `software-test-engineer` | REQ-001 v0.3, ARC-001 v0.4, PLN-001 v0.4 | **Complete (PS 5.1 & PS 7)** | VER-001 v0.5 | TC-001, TC-002, IMP-002, ASM-002 |
| `PM-002` | Execute `DEC-003` / `WP-003` (`to-do.md` `#1` branch merge & `#2` GitHub `release` environment) | `project-planner` | `project-manager` (`mamanakis`) | DRL-001 v0.5, PLN-001 v0.5, VER-001 v0.6 | **Complete** | DRL-001 v0.6, PLN-001 v0.6, VER-001 v0.7 | DEC-003, DEP-003, WP-003, RSK-004, FND-004 |
| `PM-003` | Execute `WP-004` (`PSAwake` `v2.2.0` bump, gate verification, & clean release staging branch) | `project-planner` | `project-manager` (`mamanakis`) | DRL-001 v0.6, PLN-001 v0.6, VER-001 v0.7 | **In Progress (Current)** | Pending `PSAwake.psd1` `2.2.0` | WP-004, RQ-008, RSK-004, FND-004 |
