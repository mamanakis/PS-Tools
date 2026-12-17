# 02 — Artifact Register

**Artifact ID:** REG-001  
**Version:** v0.1  
**Date:** 2026-12-16  
**Primary Owner:** Project Manager (`project-manager`)  
**Status:** Draft  

---

## 1. Canonical Project Artifacts
| Artifact ID | Canonical Artifact | File Path | Primary Owner | Key Consumers | Current Version | Status | Trace Tags |
|---|---|---|---|---|---|---|---|
| GOV-001 | Project Charter & Governance | `project/00-project-governance.md` | `project-manager` | All roles | v0.1 | Draft | GOV-001, OUT-001 |
| STD-001 | Handoff Standard | `project/01-handoff-standard.md` | `project-manager` | All roles | v1.0 | Baseline | STD-001, INT-001 |
| REG-001 | Artifact Register & Ledger | `project/02-artifact-register.md` | `project-manager` | All roles | v0.1 | Draft | REG-001, RQ-001 |
| DRL-001 | Decision, Assumption & Risk Log | `project/03-decision-risk-log.md` | `project-manager` | All roles | v0.1 | Draft | DRL-001, DEC-001 |
| REQ-001 | Requirements & Traceability Matrix | `project/04-requirements-traceability.md` | `systems-engineer` | Tech & Review roles | v0.1 | Draft | REQ-001, RQ-001 |
| ARC-001 | Architecture, Contracts & ADRs | `project/05-architecture-contracts.md` | `software-architect` | Delivery & Test roles | v0.1 | Draft | ARC-001, CMP-001 |
| PLN-001 | Backlog, Gates & Implementation | `project/06-backlog-and-increment-plan.md` | `project-planner` | All delivery roles | v0.1 | Draft | PLN-001, WP-001 |
| VER-001 | Verification Evidence & Findings | `project/07-verification-evidence.md` | `software-test-engineer` | Owner, `quality-reviewer` | v0.1 | Draft | VER-001, TC-001 |
| HND-001 | Persisted Handoff Archive | `project/08-handoff-packages.md` | `project-manager` | All roles | v0.1 | Draft | HND-001, SE-001 |

## 2. Active Handoff Ledger
> **Next Responsible Role:** **`systems-engineer`** (`SE-001`).

| Handoff ID | Title | From Role | To Role | Baseline Used | Status | Resulting Artifact Version | Trace Tags |
|---|---|---|---|---|---|---|---|
| `SE-001` | Define initial requirements and RTM for `<Project Name>` | `project-manager` | `systems-engineer` | GOV-001 v0.1 | **Staged (Current)** | REQ-001 | GOV-001, REQ-001, OUT-001, RQ-001 |
