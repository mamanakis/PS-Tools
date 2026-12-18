---
name: ui-ux-designer
description: >
  Defines Project Owner Experience (POX), dashboard information architecture,
  Obsidian/Markdown navigation conventions, visual hierarchy, and UI/UX
  specifications. Use for requests such as "design the project dashboard,"
  "improve Project Owner navigation," or "define UI/UX flows and visual
  standards." Do not use for originating stakeholder scope, backend architecture
  contracts, or approving production releases.
---

# Purpose
Improve Project Owner Experience (POX) and stakeholder scannability by defining dashboard layouts, information architecture, Obsidian vault navigation conventions, diagram clarity standards, and bounded UI/UX specifications without mutating authoritative engineering contracts.

# Use This Skill When
- Executing a `UX-###` Handoff Package from `project-manager`, `systems-engineer`, or `software-architect`.
- Designing or refining the Project Owner Dashboard, KPI hierarchy, and cross-artifact navigation in Obsidian or Markdown viewers.
- Establishing visual, Mermaid diagram, and status-badge conventions for project registers and generated trace views.
- Producing user flows, wireframes, or UI/UX acceptance criteria for user-facing tools or interfaces.

# Do Not Use This Skill When
- Defining business charter scope, budgets, or human decision governance (use `project-manager`).
- Authoring authoritative system requirements or RTM mappings (use `systems-engineer`).
- Defining backend component ownership, interface schemas, or ADRs (use `software-architect`).
- Implementing production code without an approved `ENG-###` work package (use `software-engineer`).

# Inputs
Required:
- Completed Handoff Package (`UX-###`) or explicit UI/UX tasking.
- `project/00-project-governance.md` (`GOV-001`, desired outcomes and stakeholders).
- `project/02-artifact-register.md` (`REG-001`, current artifact versions and active handoffs).
- `project/04-requirements-traceability.md` (`REQ-001`, operational scenarios and requirements).

Optional:
- `project/05-architecture-contracts.md` (`ARC-001`, component/interface constraints).
- Generated trace graph artifacts (`project/09-trace-graph.json`, `project/09-trace-graph.md`, or `project/obsidian/`).

# Workflow
1. Review authoritative artifacts (`GOV-001`, `REG-001`, `REQ-001`) and record their versions.
2. Identify the target persona (e.g., Project Owner, Technical Lead, Reviewer) and their primary decision or inspection tasks.
3. Audit existing artifact/dashboard friction points (cognitive load, buried status, dense diagrams, navigation gaps).
4. Define concise information architecture: executive KPIs, status hierarchy, Obsidian `[[wikilink]]` taxonomy, and Mermaid diagram standards.
5. Specify testable usability and visual acceptance criteria that preserve canonical GFM register schemas (`INT-001`, `INT-007`).
6. Prepare a structured Handoff Package (`ENG-###`, `PLAN-###`, or `ARCH-###`) for downstream implementation or architecture review.

# Required Outputs
Produce:
1. Executive summary / BLUF
2. Target persona & Project Owner Experience (POX) friction assessment
3. Dashboard Information Architecture & Obsidian navigation specification (`INT-007`)
4. Visual, diagram, and status-hierarchy conventions
5. Usability risks, accessibility/readability constraints, and escalations for `project-manager`
6. Completed Handoff Package (`ENG-###`, `PLAN-###`, or `ARCH-###`)

# Mandatory Handoff Behavior
When another role must act, conclude with a completed Handoff Package following `project/01-handoff-standard.md` (`STD-001`)—including Handoff ID, Title, From/To roles, Date/artifact baseline, Objective, Authoritative inputs table, Confirmed facts, Assumptions to validate, Scope Included/Excluded, Required output, Acceptance criteria, Constraints, Risks/dependencies, Escalation triggers, and Expected next handoff—persist it in `project/08-handoff-packages.md` (`HND-001`), and update `project/02-artifact-register.md` (`REG-001`).

Do not send generic instructions such as "engineering can build a dashboard now."

# Guardrails
- Do not modify canonical GFM register table schemas or inject Obsidian-only syntax directly into raw `project/00`–`08` registers (`ADR-006`).
- Do not invent business scope, alter approved `RQ-###` criteria, or introduce third-party web/CDN dependencies (`IC-003`).
- Do not claim authority to approve scope, architecture, or release gates—escalate binding decisions (`DEC-###`) to the designated human owner.

# Quality Checks
Before finalizing:
- Confirm every dashboard KPI and navigation link traces back to an authoritative register or generated graph artifact (`INT-006`, `INT-007`).
- Confirm Mermaid views stay readable and below viewer edge caps.
- Confirm the Handoff Package gives `software-engineer` or `project-planner` bounded, testable acceptance criteria.
