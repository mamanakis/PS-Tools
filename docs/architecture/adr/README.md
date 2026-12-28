# Architecture Decision Records (ADRs)

This directory records key architectural and engineering decisions in **PSAwake**, capturing context, evaluated alternatives, chosen solutions, and consequences.

---

## ADR Index

| ID | Title | Status | Summary |
|---|---|---|---|
| [ADR-001](ADR-001-win32-interop-over-synthetic-input.md) | Official Win32 Interop via Lazy Inline C# Over Synthetic Input | Accepted | Uses `kernel32.dll!SetThreadExecutionState` and `powrprof.dll!CallNtPowerInformation` via lazy `Add-Type` instead of `SendKeys`/mouse jigglers or precompiled DLLs. |
| [ADR-002](ADR-002-thread-local-lock-stacks.md) | Per-Thread Composable Lock Stacks & Frame Ownership | Accepted | Replaces a single module-global stack with per-thread LIFO stacks (`$script:AwakeStacks`), bitwise-OR flag merging, rollback on merge failure, and strict frame ownership checks. |
| [ADR-003](ADR-003-single-quoted-installer-packaging.md) | Single-Quoted Payload Packaging, Scope Isolation & Transactional Staging | Accepted | Compiles `Install-PSAwake.ps1` using single-quoted string literals, anonymous `& { ... }` scope isolation, `-NoImport`, and `.staging-*` activation and `.backup-*` rollback. |
| [ADR-004](ADR-004-ets-types-and-format-split.md) | Separation of ETS Computed Properties (`.Types.ps1xml`) and Presentation (`.Format.ps1xml`) | Accepted | Places computed members (`PromptBadge`, `RemainingFormatted`, `IsAnyAwake`) in `.Types.ps1xml` so scripts and `$PROFILE` prompts can consume them directly. |
| [ADR-005](ADR-005-brokered-launch-tracking.md) | Session-Scoped Brokered Launch Tracking | Implemented in candidate | Explicit shell activation and same-session process identity verification without changing wake ownership. |
| [ADR-006](ADR-006-detached-awake-requests.md) | Detached Awake Requests and Per-Request Cancellation | Implemented in candidate | Same-edition worker ownership, request registry, and independent waits on a shared process. |

---

## Related Architecture Documents

- [System & Software Architecture](../system-architecture.md)
- [Detailed Design & Testability Rationale](../detailed-design.md)
- [Software Requirements Specification (SRS)](../../requirements/srs.md)
