# 05 — Architecture Views, Contracts, and ADRs

**Artifact ID:** ARC-001  
**Version:** v0.1  
**Date:** 2026-12-16  
**Primary Owner:** Software Architect (`software-architect`)  
**Status:** Draft  

---

## 2. Component Ownership Model
| Component ID | Component Name | Primary Responsibility | Covered Requirements | Allowed Outbound Dependencies | Explicitly Forbidden Couplings | Trace Tags |
|---|---|---|---|---|---|---|
| CMP-001 | Core Workspace Baseline | Maintain canonical `<Project Name>` artifacts and lifecycle rules. | RQ-001 | `STD-001`, `REG-001` | Exceeding `10,000`-char instruction cap | RQ-001, INT-001, ADR-001, WP-001, TC-001 |

## 3. Interface & Contract Catalog
| Contract ID | Interface Name | Provider | Consumer | Protocol / Data Schema | Error & Failure Semantics | Versioning / Compatibility Rule | Trace Tags |
|---|---|---|---|---|---|---|---|
| INT-001 | Canonical Artifact & Handoff Schema | `CMP-001` | All skills | UTF-8 Markdown with 5 header fields and 11-section `STD-001` handoffs | Validator exits `1` on schema or link mismatch | Governed by `STD-001` v1.0 | RQ-001, CMP-001, STD-001, ADR-001, TC-001 |

## 4. Architecture Decision Records (ADRs)

### ADR-001: Artifact-Driven Federated Handoff Baseline
- **Date:** 2026-12-16 | **Status:** Proposed (`DEC-001`)
- **Context:** `<Project Name>` requires auditable multi-role delivery without relying on chat transcripts.
- **Options Considered:**
  1. **Option A (Versioned Markdown Registers + `STD-001` Archive):** Coordinate roles via `project/00`–`08`. *Pros:* Deterministic, chat-free auditability. *Cons:* Requires `REG-001` discipline.
  2. **Option B (Ad-hoc Chat Delegation):** Rely on conversational history alone. *Pros:* Zero setup. *Cons:* Loses traceability across sessions.
- **Recommended Decision:** **Option A.**
