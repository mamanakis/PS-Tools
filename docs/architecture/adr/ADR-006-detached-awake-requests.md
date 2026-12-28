# ADR-006: Detached Awake Requests and Per-Request Cancellation

- **Status:** Implemented in the v2.7.0 candidate; release verification is tracked separately.
- **Related requirements:** FR-02.6, FR-03.9–FR-03.11, FR-05.6, FR-05.7.

## Context

A foreground thread cannot continue to own a Windows execution-state request after its host exits. A brokered launcher can also hand a second desktop off to a running client, leaving two requests with the same watched process. Cancellation must act on one Awake request, not on the watched process.

## Decision

- Use one same-edition worker process per background request. The installed `PSAwake.Worker.ps1` imports the colocated manifest and dispatches an allowlisted command and options received over redirected pipes. The worker acquires, updates, and restores its own thread state under [ADR-002](ADR-002-thread-local-lock-stacks.md); no Win32 request is transferred between threads. The caller receives a request snapshot only after the worker publishes readiness. Foreground behavior and outputs remain the default.
- Publish request snapshots under the local Windows user profile, scoped by session. The snapshot records the request ID, owner PID and creation time, watched process names and PIDs, status, and timing. It does not persist launch targets, raw URIs, or native arguments. The caller uses the request ID, not the watched PID, to signal cancellation. Records with unverifiable owners are excluded from status. This is a local coordination mechanism, not a trust boundary against the same user account.
- Extend [ADR-005](ADR-005-brokered-launch-tracking.md) with opt-in reuse. A single verified existing match can be selected when no viable new match remains. A per-user mutex in the Windows session serializes reuse-enabled launch and discovery, not steady-state waits. Each request retains its own handles and cleanup path even when two requests watch the same process.

## Consequences

No service, scheduled task, or elevation is required. Each detached request costs one PowerShell process. Script execution policy applies to the worker; logoff, restart, or a host policy that terminates child processes can end the request. Tracking a shared process does not identify individual remote desktop disconnects. A service or persistent broker was not needed for the normal terminal-closure case and would add deployment and lifecycle obligations.

## Verification

See the [background and shared-worker verification map](../../verification/traceability-matrix.md#background-and-shared-worker-verification). In-process tests and actual child-process tests supplement, but do not replace, the [interactive Windows checks](../../verification/test-strategy.md#shared-windows-app-worker-and-detached-requests-interactive-windows).
