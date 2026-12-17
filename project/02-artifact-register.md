# 02 — Artifact Register

**Artifact ID:** REG-001  
**Version:** v0.4  
**Date:** 2026-12-17  
**Primary Owner:** Project Manager (`project-manager`)  
**Status:** Active — Increment 1 Approved (`mamanakis`); `TEST-002` Complete  

---

## 1. Canonical Project Artifacts
| Artifact ID | Canonical Artifact | File Path | Primary Owner | Key Consumers | Current Version | Status |
|---|---|---|---|---|---|---|
| GOV-001 | Project Charter & Governance | `project/00-project-governance.md` | `project-manager` | All roles | v0.3 | Active (Approved by `mamanakis`) |
| STD-001 | Handoff Standard | `project/01-handoff-standard.md` | `project-manager` | All roles | v1.0 | Baseline |
| REG-001 | Artifact Register & Ledger | `project/02-artifact-register.md` | `project-manager` | All roles | v0.4 | Active |
| DRL-001 | Decision, Assumption & Risk Log | `project/03-decision-risk-log.md` | `project-manager` | All roles | v0.3 | Active (`DEC-001`, `DEC-002` Approved) |
| REQ-001 | Requirements & Traceability Matrix | `project/04-requirements-traceability.md` | `systems-engineer` | Tech & Review roles | v0.2 | Active (Reconciled) |
| ARC-001 | Architecture, Contracts & ADRs | `project/05-architecture-contracts.md` | `software-architect` | Delivery & Test roles | v0.3 | Active (`ADR-001` Accepted) |
| PLN-001 | Backlog, Gates & Implementation | `project/06-backlog-and-increment-plan.md` | `project-planner` | All delivery roles | v0.3 | Active (Increment 1 Approved) |
| VER-001 | Verification Evidence & Findings | `project/07-verification-evidence.md` | `software-test-engineer` | Owner, `quality-reviewer` | v0.4 | Approved (`TC-001` & `TC-002` Verified) |
| HND-001 | Persisted Handoff Archive | `project/08-handoff-packages.md` | `project-manager` | All roles | v0.4 | Active |

## 2. Active Handoff Ledger
> **Next Responsible Role:** **`project-planner`** (`PLAN-002`) — `TEST-002` (`TC-001` via `project/tools/validate_projectos.py` & PS 5.1/7 `TC-002`) completed.

| Handoff ID | Title | From Role | To Role | Baseline Used | Status | Resulting Artifact Version | Trace Tags |
|---|---|---|---|---|---|---|---|
| `SE-001` | Reconcile requirements & RTM with `PSAwake` v2.1.0 | `project-manager` | `systems-engineer` | GOV-001 v0.2, `requirements.md` v2.1.0 | **Complete** | REQ-001 v0.2 | GOV-001, REQ-001, OUT-001, RQ-001–RQ-008 |
| `ARCH-001` | Reconcile architecture, contracts & ADRs with `PSAwake` v2.1.0 | `project-manager` | `software-architect` | REQ-001 v0.2, `architecture.md` | **Complete** | ARC-001 v0.2 | ARC-001, CMP-001–CMP-005, ADR-001–ADR-005 |
| `TEST-001` | Execute `Invoke-Build.ps1 -Coverage` & record `VER-001` evidence | `project-manager` | `software-test-engineer` | DRL-001 v0.2, `coding-standards.md` | **Complete (PS 7)** | VER-001 v0.2 | VER-001, TC-002, ASM-002, RSK-003 |
| `PLAN-001` | Populate Increment 1 backlog, dependency gates & `WP-002` | `systems-engineer`, `software-architect` | `project-planner` | REQ-001 v0.2, ARC-001 v0.2 | **Complete** | PLN-001 v0.2 | PLN-001, DEP-001, DEP-002, WP-001, WP-002 |
| `QR-001` | Audit Planning Gate (`CHK-001`) & Baseline Gate (`CHK-002`) | `project-planner`, `software-test-engineer` | `quality-reviewer` | GOV-001 v0.2, REQ-001 v0.2, ARC-001 v0.2, PLN-001 v0.2, VER-001 v0.2 | **Complete (Conditional)** | VER-001 v0.3 | CHK-001, CHK-002, FND-001–FND-003 |
| `PM-001` | Present Human Decision Brief for `DEC-001` & `DEC-002` | `quality-reviewer` | `project-manager` (`mamanakis`) | VER-001 v0.3, DRL-001 v0.2 | **Complete** | GOV-001 v0.3, DRL-001 v0.3 | DEC-001, DEC-002, ADR-001, FND-001 |
| `TEST-002` | Run `project/tools/validate_projectos.py` (`TC-001`) & PS 5.1 `TC-002` | `project-manager` | `software-test-engineer` | GOV-001 v0.3, DRL-001 v0.3, VER-001 v0.4 | **Complete (PS 5.1 & PS 7)** | VER-001 v0.4 | TC-001, TC-002, ASM-003, FND-002, FND-003 |
| `PLAN-002` | Plan Increment 2 backlog & scope after Increment 1 gate closure | `project-manager` | `project-planner` | PLN-001 v0.3, VER-001 v0.4 | **Staged (Current)** | PLN-001 | PLN-001, VER-001, OUT-001, OUT-002, WP-001, WP-002 |
