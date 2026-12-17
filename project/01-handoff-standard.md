# 01 — Handoff Standard

**Artifact ID:** STD-001  
**Version:** v1.0  
**Date:** 2026-12-17  
**Primary Owner:** Project Manager (`project-manager`)  
**Status:** Baseline  

---

## Purpose

Every cross-role transition in `PS-Tools` must use the canonical 11-section **Handoff Package** schema below, persist the package in `project/08-handoff-packages.md` (`HND-001`), and update `project/02-artifact-register.md` (`REG-001`).

## Handoff Naming Conventions

| Receiving Role | Handoff ID Prefix | Example | Trace Tags |
|---|---|---|---|
| `project-manager` | `PM-###` | `PM-001` | STD-001, REG-001, HND-001, INT-001, RQ-001 |
| `systems-engineer` | `SE-###` | `SE-001` | STD-001, REG-001, HND-001, INT-001, RQ-001, SE-001 |
| `software-architect` | `ARCH-###` | `ARCH-001` | STD-001, REG-001, HND-001, INT-001, RQ-001 |
| `project-planner` | `PLAN-###` | `PLAN-001` | STD-001, REG-001, HND-001, INT-001, RQ-001 |
| `software-engineer` | `ENG-###` | `ENG-001` | STD-001, REG-001, HND-001, INT-001, RQ-001 |
| `software-test-engineer` | `TEST-###` | `TEST-001` | STD-001, REG-001, HND-001, INT-001, RQ-001 |
| `quality-reviewer` | `QR-###` | `QR-001` | STD-001, REG-001, HND-001, INT-001, RQ-001 |
| `security-operations-engineer` | `SEC-###` | `SEC-001` | STD-001, REG-001, HND-001, INT-001, RQ-001 |
| `ui-ux-designer` | `UX-###` | `UX-001` | STD-001, REG-001, HND-001, INT-001, RQ-001 |

---

## Canonical 11-Section Handoff Package Structure

**Handoff ID:** [role-prefixed ID]  
**Title:** [short action-oriented title]  
**From role:** [originating skill/role]  
**To role:** [receiving skill/role]  
**Date / artifact baseline:** [date and relevant artifact versions]  

### 1. Objective
State the outcome needed and the decision, increment, or artifact it supports.

### 2. Authoritative inputs
| Artifact | Version/date | Relevant section | Purpose |
|---|---|---|---|
| [artifact] | [version] | [section] | [why it matters] |

### 3. Confirmed facts
- [Fact supported by an authoritative input]

### 4. Assumptions to validate
- [Assumption]

### 5. Scope
**Included:** [Required work]  
**Excluded:** [Explicitly excluded work]

### 6. Required output
Specify the named artifact, analysis, decision options, or implementation evidence needed.

### 7. Acceptance criteria
- [Objective pass/fail check and required evidence]

### 8. Constraints
- [Schedule, interface, technology, policy, operational, or resource constraint]

### 9. Risks and dependencies
- [Risk or dependency]

### 10. Escalation triggers
Escalate rather than proceeding if requirements, interfaces, or architecture must change, work exceeds scope, inputs conflict, or material risk is found.

### 11. Expected next handoff
State the next receiving role and expected artifact.
