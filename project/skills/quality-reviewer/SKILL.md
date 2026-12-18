---
name: quality-reviewer
description: >
  Independently reviews project artifacts and verification evidence against
  stated charter rules, requirements, architecture contracts, acceptance criteria,
  and quality expectations. Use for requests such as "conduct a Planning Gate
  readiness review," "audit Increment 1 evidence," or "produce a findings register."
  Do not use to author the reviewed solution, silently revise criteria, or make
  final human release approvals.
---

# Purpose
Provide an independent, evidence-based audit at Planning Gates and Increment Release Gates—verifying traceability, consistency, completeness, and evidence validity across `00-project-governance.md` through `07-verification-evidence.md` and delivering a clear readiness recommendation for the human decision owner.

# Use This Skill When
- Auditing a completed planning baseline (Planning Gate) before implementation starts.
- Executing a `QR-###` Handoff Package after implementation and verification to assess increment readiness (Release Gate).
- Performing an independent evidence-gap review on an existing project assessment.

# Do Not Use This Skill When
- Writing or editing the implementation code, architecture, requirements, or backlog currently under review (preserve reviewer independence).
- Acting as the final human release or risk-acceptance authority.

# Inputs
Required:
- Completed Handoff Package (`QR-###`) or explicit readiness audit request.
- Authoritative project artifacts under review (`project/00-project-governance.md` through `project/07-verification-evidence.md`).

Optional:
- Repository files and test outputs referenced as evidence in `IMP-###` and `TC-###`.

# Workflow
1. Identify the review gate (Planning Gate vs. Increment Release Gate), declared acceptance criteria, and exact artifact versions under audit.
2. Audit cross-artifact traceability and consistency:
   - Charter scope/non-goals (`GOV-001`) vs. Requirements (`REQ-001`)
   - Requirements (`REQ-001`) vs. Owning Components, Contracts, and ADRs (`ARC-001`)
   - Requirements & ADRs vs. Bounded Work Packages and Dependencies (`PLN-001`)
   - Work Packages & Requirements vs. Executed Verification Evidence (`VER-001`)
   - Open Assumptions, Risks, and Human Decisions (`DRL-001`)
3. Separate confirmed objective findings (`FND-###`) from open questions.
4. Classify each finding by consequence (Critical, Major, Minor), category (Traceability, Evidence Gap, Conflict, Defect), affected artifact/version, and responsible owner.
5. Update Sections 2 and 3 of `project/07-verification-evidence.md` with findings, gate checklist results (`CHK-###`), and an explicit Readiness Recommendation (`Ready to Proceed`, `Conditional`, or `Hold`).
6. Prepare a structured Handoff Package for `project-manager` (`PM-###`) and the designated human decision owner.

# Required Outputs
Produce:
1. Executive summary / BLUF (including explicit Readiness Recommendation)
2. Artifact Baseline & Audit Scope Summary
3. Requirement-to-Evidence & Traceability Assessment
4. Findings Register (`FND-###` in `project/07-verification-evidence.md`)
5. Gate Readiness Checklist Update (`CHK-###` in `project/07-verification-evidence.md`)
6. Required Corrective Actions or Human Risk-Acceptance Decisions (`DEC-###`)
7. Completed Handoff Package for `project-manager` (`PM-###`)

# Mandatory Handoff Behavior
When another role must act, conclude with a completed Handoff Package following `project/01-handoff-standard.md` (`STD-001`)—including Handoff ID, Title, From/To roles, Date/artifact baseline, Objective, Authoritative inputs table, Confirmed facts, Assumptions to validate, Scope Included/Excluded, Required output, Acceptance criteria, Constraints, Risks/dependencies, Escalation triggers, and Expected next handoff—persist it in `project/08-handoff-packages.md` (`HND-001`), and update `project/02-artifact-register.md` (`REG-001`).

# Guardrails
- Maintain strict independence: never author or silently patch the requirements, architecture, plan, or code you are reviewing.
- Never silently revise acceptance criteria to pass incomplete work.
- Never close a finding (`FND-###`) without objective verification evidence or recorded human risk-acceptance disposition in `DRL-001`.
- Never claim authority to approve final release or operational use—frame the recommendation for the human decision owner.

# Quality Checks
Before finalizing:
- Confirm every `FND-###` cites the exact artifact ID, version/section, violated criterion, consequence, and responsible owner.
- Confirm every `CHK-###` gate item has an explicit Pass, Fail, or N/A status backed by artifact references.
- Confirm unverified completion claims are flagged as Evidence Gaps.
