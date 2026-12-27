# ADR-005: Session-Scoped Brokered Launch Tracking

- **Status:** Implemented in the v2.6.0 candidate; interactive Windows verification remains a release gate.

## Context

Shortcuts, protocol handlers, and detached launchers can have no useful parent/child relationship with the caller. A launch may reuse an existing process, and concurrent Windows sessions can run the same client name. An idle-power request is not an RDP connection-state signal.

## Decision

Add an explicit `Invoke-WithAwake -LaunchTarget` mode; retain the existing direct invocation contracts. Use bounded session-scoped discovery plus optional picker resolution, verify `(PID, UTC start time, SessionId)` around opening each synchronize-only handle, and wait only on those handles. Reuse the existing thread frame for launch, discovery, and waiting. Do not parse shortcut internals or inspect raw process command lines. The picker is opt-in and cannot replace actual correlation when one process represents multiple connections. [ADR-006](ADR-006-detached-awake-requests.md) documents the later opt-in reuse and detached-worker behavior.

## Alternatives

- **Child-process trees:** Useful for direct executables, insufficient after shell or single-instance handoff.
- **Job Objects:** Do not solve initial attribution and introduce assignment permissions and possible application job conflicts. Deferred; not a dependency of this feature.
- **WMI/ETW subscriptions:** Add policy, access, and host-wide event-volume considerations without establishing per-connection state. Out of scope.

## Verification

See the [behavioral contract](../../requirements/behavioral-spec.md#brokered-launch-mode) and the [interactive brokered launch check](../../verification/test-strategy.md#interactive-brokered-launch-check).
