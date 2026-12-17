# 00 — Project Governance & Charter

**Artifact ID:** GOV-001  
**Version:** v0.3  
**Date:** 2026-12-17  
**Primary Owner:** Project Manager (`project-manager`)  
**Status:** Active — Increment 1 Approved  

---

## 1. Project Charter
- **Project Name:** `PS-Tools`
- **Mode:** [ ] Greenfield Build | [x] Assessment | [ ] Modernization | [ ] Pilot
- **Designated Human Decision Owner:** `mamanakis` (`DEC-001` Approved)

| ID | Outcome | Measurable Success Criterion | Target Increment | Trace Tags |
|---|---|---|---|---|
| OUT-001 | Validated Increment 1 baseline | 100% of `RQ-001`–`RQ-008`, `CMP-001`–`CMP-005`, `ADR-001`–`ADR-005`, and `WP-001`–`WP-002` reconciled in `project/00`–`08`. | Increment 1 | DEC-001, RQ-001, CMP-001, ADR-001, WP-001, TC-001 |
| OUT-002 | Verified `PSAwake` v2.1.0 baseline | `Invoke-Build.ps1 -Coverage` passes Gates 1–4 (`0` analyzer findings, `>= 85%` Pester coverage, compiled `dist\Install-PSAwake.ps1`). | Increment 1 | DEC-002, RQ-002, RQ-008, WP-002, TC-002 |

## 2. Stakeholder & Human Authority Register
| Stakeholder / Role | Person / Org | Authority Domain | Consulted Skills |
|---|---|---|---|
| Project Owner | `mamanakis` | Scope, priorities, risk & release decisions | `project-manager`, `project-planner`, `quality-reviewer` |
| Technical Lead | TBD (`DEC-001`) | Architecture baseline, ADRs, contracts | `software-architect`, `systems-engineer`, `software-engineer` |
