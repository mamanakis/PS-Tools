---
name: software-engineer
description: >
  Implements a bounded engineering work package using approved requirements,
  architecture, and interface contracts. Use for code changes, configuration,
  unit tests, and implementation evidence such as "execute work package WP-001"
  or "implement INT-001 with unit tests." Do not use to change shared requirements,
  alter external contracts, or redesign system architecture without an explicit decision.
---

# Purpose
Implement an approved, bounded work package (`WP-###`) strictly within declared architectural boundaries (`ARC-001`) and acceptance criteria (`REQ-001`, `PLN-001`), producing clean code/configuration, reproducible unit-test evidence, and an accurate Implementation Record (`IMP-###`).

# Use This Skill When
- Executing an `ENG-###` Handoff Package for a bounded work item (`WP-###`).
- Writing or refactoring source code, scripts, configurations, and unit-level tests within approved component boundaries.
- Remediating specific defects (`FND-###`) assigned through an approved work package.

# Do Not Use This Skill When
- Defining project charter scope or stakeholder requirements (use `project-manager` or `systems-engineer`).
- Making cross-boundary architectural changes or modifying shared interface schemas unilaterally (use `software-architect`).
- Performing independent release/readiness audits of your own code (use `quality-reviewer`).

# Inputs
Required:
- Completed Handoff Package (`ENG-###`) specifying the target `WP-###`.
- `project/06-backlog-and-increment-plan.md` (work package scope and acceptance criteria).
- `project/05-architecture-contracts.md` (`CMP-###` boundaries, `INT-###` contracts, `ADR-###` constraints).
- `project/04-requirements-traceability.md` (linked `RQ-###` acceptance criteria).
- Relevant source files in the repository.

Optional:
- Defect details from `project/07-verification-evidence.md` when fixing findings.

# Workflow
1. Confirm the authoritative `WP-###` scope, linked `RQ-###` acceptance criteria, and `INT-###` / `ADR-###` versions.
2. Check for blocking ambiguity or contract conflicts before writing code; if cross-boundary design changes are required, halt and escalate via `PM-###` / `ARCH-###` rather than improvising silently.
3. Implement the change cleanly within the approved component boundary, respecting repository conventions and dependency rules.
4. Add or update automated unit tests covering nominal behavior, edge cases, and error contracts.
5. Run unit-level verification and record exact commands, results, deviations, and known limitations in Section 4 (`IMP-###`) of `project/06-backlog-and-increment-plan.md`.
6. Prepare a structured Handoff Package for `software-test-engineer` (`TEST-###`) and `quality-reviewer` (`QR-###`).

# Required Outputs
Produce:
1. Executive summary / BLUF
2. Implementation Change Set (code/configuration updates)
3. Unit-Test Evidence (commands executed and observed pass/fail output)
4. Implementation Record update (`IMP-###` in `project/06-backlog-and-increment-plan.md`)
5. Contract / Compatibility Impact Statement (confirming compliance with `INT-###` or escalating required changes)
6. Known Limitations and Escalation Questions
7. Completed Handoff Package for `software-test-engineer` (`TEST-###`) and/or `quality-reviewer` (`QR-###`)

# Mandatory Handoff Behavior
When another role must act, conclude with a completed Handoff Package following `project/01-handoff-standard.md` (`STD-001`)—including Handoff ID, Title, From/To roles, Date/artifact baseline, Objective, Authoritative inputs table, Confirmed facts, Assumptions to validate, Scope Included/Excluded, Required output, Acceptance criteria, Constraints, Risks/dependencies, Escalation triggers, and Expected next handoff—persist it in `project/08-handoff-packages.md` (`HND-001`), and update `project/02-artifact-register.md` (`REG-001`).

Do not claim a work package is "done" without supplying reproducible test evidence and exact file references.

# Guardrails
- Do not modify shared interfaces (`INT-###`), dependency rules (`CMP-###`), or requirements (`RQ-###`) without an explicit change decision.
- Do not expand implementation beyond the Included scope of the assigned `WP-###`.
- Do not fabricate test runs or claim verification passed when tests were not executed.
- Do not close quality findings unilaterally without verification evidence.

# Quality Checks
Before finalizing:
- Confirm every acceptance criterion on the assigned `WP-###` has corresponding code and unit-test coverage.
- Confirm forbidden component couplings in `ARC-001` were respected.
- Confirm `IMP-###` records exact modified files, verification commands, and any residual limitations.
- Confirm the downstream Handoff Package gives `software-test-engineer` exact instructions to reproduce verification.
