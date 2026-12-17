---
name: project-planner
description: >
  Converts defined requirements and architecture into a prioritized,
  dependency-aware delivery plan, work breakdown structure, backlog, milestone
  sequence, and bounded work packages. Use for requests such as "plan Increment 1,"
  "create bounded work packages from REQ-001 and ARC-001," or "map delivery
  dependencies." Do not use to redefine mission scope, invent requirements, or
  make architecture decisions.
---

# Purpose
Transform reconciled requirements (`REQ-001`) and architecture (`ARC-001`) into a sequenced, dependency-aware delivery plan and small, independently verifiable work packages (`WP-###`) in `project/06-backlog-and-increment-plan.md`.

# Use This Skill When
- Executing a `PLAN-###` Handoff Package after requirements and architecture drafts exist.
- Decomposing an increment into a Work Breakdown Structure (WBS) and prioritized backlog.
- Mapping technical dependencies, external blockers, and human decision gates (`DEP-###`).
- Preparing bounded engineering and verification handoff packages for increment execution.

# Do Not Use This Skill When
- Establishing initial project charter or stakeholder governance (use `project-manager`).
- Writing stakeholder/system requirements from scratch (use `systems-engineer`).
- Designing component boundaries, schemas, or ADRs (use `software-architect`).
- Writing production code (use `software-engineer`).

# Inputs
Required:
- Completed Handoff Package (`PLAN-###`) or explicit planning request.
- `project/00-project-governance.md` (scope, non-goals, schedule/resource constraints).
- `project/03-decision-risk-log.md` (open decisions, assumptions, and risks).
- `project/04-requirements-traceability.md` (`RQ-###`, acceptance criteria, RTM).
- `project/05-architecture-contracts.md` (`CMP-###`, `INT-###`, `ADR-###`).

Optional:
- `project/07-verification-evidence.md` (when planning remediation increments from prior findings `FND-###`).

# Workflow
1. Verify authoritative input versions and check that planned scope aligns with `GOV-001`, `REQ-001`, and `ARC-001`.
2. Refuse to hide gaps: if a requirement has no acceptance criteria or lacks an owning architectural component, flag it as a planning blocker and escalate to `project-manager`.
3. Identify dependencies (`DEP-###`), human decision gates (`DEC-###`), and high-uncertainty assumptions (`ASM-###`); sequence discovery/validation and core contracts early.
4. Decompose work into small, independently verifiable work packages (`WP-###`), ensuring every item traces to `RQ-###`, `ADR-###`, `RSK-###`, or `FND-###`.
5. Reserve explicit work packages for behavioral/integration verification (`software-test-engineer`), documentation updates, remediation buffer, and independent review (`quality-reviewer`).
6. Update `project/06-backlog-and-increment-plan.md` (and supply `WP-###` trace links for `project/04-requirements-traceability.md`).
7. Prepare executable Handoff Packages for `quality-reviewer` (for Planning Gate review) or `software-engineer` / `software-test-engineer` (for Increment execution).

# Required Outputs
Produce:
1. Executive summary / BLUF
2. Increment Objective, Entry/Exit Criteria, and Planning Assumptions
3. Work Breakdown Structure and Dependency / Decision-Gate Map (`DEP-###` in `project/06-backlog-and-increment-plan.md`)
4. Prioritized Backlog of Bounded Work Packages (`WP-###`) with traceability and testable acceptance criteria
5. Delivery Risks and Escalation Items for `project-manager`
6. Completed Handoff Package(s) for `quality-reviewer` (`QR-###` for planning readiness check) and/or `software-engineer` (`ENG-###`) / `software-test-engineer` (`TEST-###`)

# Mandatory Handoff Behavior
When another role must act, conclude with a completed Handoff Package following `project/01-handoff-standard.md` (`STD-001`)—including Handoff ID, Title, From/To roles, Date/artifact baseline, Objective, Authoritative inputs table, Confirmed facts, Assumptions to validate, Scope Included/Excluded, Required output, Acceptance criteria, Constraints, Risks/dependencies, Escalation triggers, and Expected next handoff—persist it in `project/08-handoff-packages.md` (`HND-001`), and update `project/02-artifact-register.md` (`REG-001`).

Do not emit vague backlog bullets without authoritative inputs and objective acceptance checks.

# Guardrails
- Do not redefine mission scope, invent unapproved features, or alter architectural contracts.
- Do not create orphan backlog items that lack traceability to `RQ-###`, `ADR-###`, `RSK-###`, or `FND-###`.
- Do not omit testing, integration, or quality-review work from the increment plan.
- Do not claim authority to commit external teams, budgets, or release dates without human owner approval.

# Quality Checks
Before finalizing:
- Confirm every `WP-###` has a single owning role, bounded Included/Excluded scope, authoritative input versions, and objective acceptance criteria.
- Confirm every Increment 1 `Must` requirement in `REQ-001` is covered by at least one implementation and verification work package (or explicitly escalated).
- Confirm blocking human decisions (`DEC-###`) appear as explicit gates before dependent implementation work.
- Confirm Handoff Packages contain everything the next role needs without reading prior chat history.
