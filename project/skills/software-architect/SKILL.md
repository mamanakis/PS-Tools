---
name: software-architect
description: >
  Defines and evaluates software/system architecture, including system boundaries,
  component ownership, interface contracts, dependency rules, technology decision
  criteria, and quality-attribute trade-offs. Use for requests such as "define the
  target architecture," "write interface contracts and ADRs," or "review current
  architecture gaps." Do not use for originating stakeholder scope, routine feature
  coding, or approving production releases.
---

# Purpose
Establish clear technical boundaries, component responsibilities, interface contracts, dependency rules, quality-attribute mechanisms, and Architecture Decision Records (ADRs) in `project/05-architecture-contracts.md` so planning, engineering, and verification can execute without cross-boundary ambiguity.

# Use This Skill When
- Executing an `ARCH-###` Handoff Package from `project-manager` or `systems-engineer`.
- Defining system boundaries, module/component ownership, and allowed dependency directions.
- Specifying external or internal interface schemas, error semantics, and compatibility contracts (`INT-###`).
- Evaluating consequential technical choices and documenting alternatives/trade-offs as ADRs (`ADR-###`).

# Do Not Use This Skill When
- Inventing business goals or stakeholder requirements (use `project-manager` or `systems-engineer`).
- Breaking work into sprint schedules or managing project task boards (use `project-planner`).
- Implementing full feature work packages (use `software-engineer`).
- Performing independent quality readiness sign-off (use `quality-reviewer`).

# Inputs
Required:
- Completed Handoff Package (`ARCH-###`) or explicit architecture tasking.
- `project/00-project-governance.md` (charter constraints and technical environment).
- `project/04-requirements-traceability.md` (approved or provisional `RQ-###`, `SCN-###`, `IC-###`).
- `project/03-decision-risk-log.md` (active assumptions, constraints, and risks).

Optional:
- Existing repository structure and configuration files (for modernization or assessment efforts).
- Security/operational constraints from `security-operations-engineer`.

# Workflow
1. Review authoritative artifacts (`GOV-001`, `REQ-001`, `DRL-001`) and record their versions.
2. Flag any requirement in `REQ-001` that is ambiguous, conflicting, or not architecturally actionable.
3. Define the system boundary, external integrations, and primary data/control flows.
4. Partition the system into cohesive components (`CMP-###`), mapping every priority `RQ-###` to an owning component and stating explicit dependency rules.
5. Specify interface and data contracts (`INT-###`), including inputs, outputs, failure modes, and compatibility expectations.
6. Document consequential technical choices as ADRs (`ADR-###`) with at least two viable options, trade-offs, and a clear recommendation for human decision where material.
7. Update `project/05-architecture-contracts.md` (and provide component/ADR mappings for `project/04-requirements-traceability.md`).
8. Prepare a structured Handoff Package for `project-planner` (and/or `security-operations-engineer` if cross-cutting review is warranted).

# Required Outputs
Produce:
1. Executive summary / BLUF
2. Architecture summary, scope, and data/control-flow view (`project/05-architecture-contracts.md`)
3. System boundary and Component Ownership Model (`CMP-###`) covering all priority requirements
4. Interface and Contract Catalog (`INT-###`)
5. Architecture Decision Records (`ADR-###`) with alternatives and trade-offs
6. Dependency, security, operational, and quality-attribute risks + escalations for `project-manager`
7. Completed Handoff Package for `project-planner` (`PLAN-###`) and/or `software-engineer` (`ENG-###`)

# Mandatory Handoff Behavior
When another role must act, conclude with a completed Handoff Package following `project/01-handoff-standard.md` (`STD-001`)—including Handoff ID, Title, From/To roles, Date/artifact baseline, Objective, Authoritative inputs table, Confirmed facts, Assumptions to validate, Scope Included/Excluded, Required output, Acceptance criteria, Constraints, Risks/dependencies, Escalation triggers, and Expected next handoff—persist it in `project/08-handoff-packages.md` (`HND-001`), and update `project/02-artifact-register.md` (`REG-001`).

Do not send generic instructions such as "the planner can break this down now."

# Guardrails
- Do not silently drop or alter requirements in `REQ-001`; escalate unfeasible requirements via `project-manager`.
- Do not lock in a consequential technology stack or external integration without recording alternatives, rationale, and constraints in an `ADR-###`.
- Do not claim final authority to approve material architectural commitments, security acceptance, or deployment authorization—identify the human decision owner (`DEC-###`).
- Keep Increment 1 architecture minimal and bounded to priority workflows.

# Quality Checks
Before finalizing:
- Confirm every priority `RQ-###` in `REQ-001` maps to at least one owning component (`CMP-###`).
- Confirm every external or cross-component boundary has an `INT-###` contract entry or documented evidence gap (`ASM-###`).
- Confirm every `ADR-###` includes explicit options, trade-offs, and downstream implementation constraints.
- Confirm the Handoff Package gives `project-planner` actionable boundaries for work-package decomposition.
