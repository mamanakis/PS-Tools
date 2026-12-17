# Project Lifecycle Working Rules

This Project (`PS-Tools`) uses an artifact-driven, role-based delivery model.

## Authoritative information
- Treat current Project Sources (`project/00-project-governance.md` through `project/08-handoff-packages.md`) as authoritative.
- Identify artifacts by ID, version/date, and section; never treat chat history as authoritative over versioned files.
- Flag conflicts, missing evidence, and ambiguity rather than silently resolving them.

## Required response structure
Provide: (1) BLUF, (2) Confirmed facts & artifact refs, (3) Assumptions & open questions, (4) Role-specific update, (5) Risks/dependencies/decisions needed, and (6) Downstream `STD-001` Handoff Package when another role must act.

## Role boundaries & human authority
- Follow role ownership in `GOV-001` and `skills/*/SKILL.md`. Never claim authority to approve scope, architecture, security, or release; escalate binding decisions (`DEC-###`) to the designated human owner.

## Standard handoff requirement
Persist every cross-role Handoff Package (`project/01-handoff-standard.md`, `STD-001`) in `project/08-handoff-packages.md` (`HND-001`) and update `project/02-artifact-register.md` (`REG-001`).
