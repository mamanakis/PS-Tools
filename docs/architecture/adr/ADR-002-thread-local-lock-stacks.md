# ADR-002: Per-Thread Composable Lock Stacks & Frame Ownership

- **Status:** Accepted
- **Related Requirements:** `FR-04`, `NFR-01`

---

## Context

`kernel32.dll!SetThreadExecutionState` is inherently **thread-scoped** in Windows: each OS thread holds its own independent execution state mask, and calling `SetThreadExecutionState` overwrites the calling thread's previous flags. Two failure modes arise with naive state tracking:

1. **Same-Thread Nesting Downgrade:** If an outer caller runs `Invoke-WithAwake -DisplayOn` (`0x80000003`) and an inner helper calls `Invoke-WithAwake` (`0x80000001`), naive state setting downgrades the display lock during the inner call and clears the outer lock early on inner exit.
2. **Concurrent Runspace Collision:** A single module-global stack (`$script:AwakeStack`) shared across concurrent PowerShell runspaces or threads corrupts LIFO ordering when Thread A enters first and exits while Thread B is still active, or attempts to restore Thread A's Win32 state from Thread B.

---

## Decision

1. **Per-Thread Stack Dictionary (`$script:AwakeStacks`):**
   - Store active lock frames in `[System.Collections.Concurrent.ConcurrentDictionary[int, System.Collections.Generic.Stack[object]]]` keyed by `[System.Environment]::CurrentManagedThreadId` via `Get-AwakeThreadStack`.
2. **Bitwise-OR Flag Merging & Rollback:**
   - Nested calls on the same thread merge `parent.EffectiveRawState -bor $requestedFlags` so stronger outer flags (`ES_DISPLAY_REQUIRED`) are preserved.
   - If `SetThreadExecutionState` reveals additional supported flags already present on the calling thread, reapply the merged mask while recording `PreviousRawState` for restoration. If the merge call fails, attempt rollback before throwing `MergeExecutionStateFailed`.
3. **Strict Ownership Validation (`Exit-AwakeState`):**
   - Each frame carries a `Guid` `Id` and `ThreadId`. `Exit-AwakeState` throws `CrossThreadAwakeExit` for a different thread and `InvalidAwakeFrameOwnership` for an unknown frame or an attempt to bypass a live frame.
4. **Thread-Scoped `Module.OnRemove`:**
   - Unload cleanup attempts to restore the baseline on the executing thread and removes that thread's stack entry only if restoration succeeds.

---

## Amendment — 2026-12-21

- Release restores the saved prior flags on the owning thread before popping the frame. Retry once if the first restore fails. If both attempts fail, retain the frame as `RestorePending` and report `RestoreExecutionStateFailed` without replacing the workload's error. A failed acquisition rollback also leaves a recovery frame.
- A later acquisition first tries to recover pending cleanup on the same thread. An outer release may remove completed pending children with its own frame after restoring the outer baseline; it never skips a live child.
- Lock-aware display may change the foreground frame's display contribution only on its owning thread. Inherited display flags and the system request remain intact. See the [behavioral specification](../../requirements/behavioral-spec.md#23-release-algorithm-exit_awake_stateframe) for release rules.

---

## Consequences

- **Positive:** Nested `Invoke-WithAwake` calls compose safely without downgrading outer `DisplayRequired` locks, and concurrent runspaces exiting out of global LIFO order remain completely isolated.
- **Positive:** Ownership bugs (cross-thread disposal or out-of-order frame release) fail fast with deterministic `FullyQualifiedErrorId` values rather than silently corrupting thread state.
- **Trade-off:** `Get-AwakeStatus` reports `IsSessionActive` / `NestingDepth` for the calling thread's session while relying on `CallNtPowerInformation` (`OSSystemRequired` / `OSDisplayRequired`) to surface wake locks held by other threads or processes.
