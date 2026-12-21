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
   - When a thread's stack is empty, if `SetThreadExecutionState` reveals pre-existing external thread flags, re-apply `previous -bor requested` while recording the original `PreviousRawState` for restoration; if the second Win32 call returns `0`, perform best-effort rollback to `PreviousRawState` before throwing `MergeExecutionStateFailed`.
3. **Strict Ownership Validation (`Exit-AwakeState`):**
   - Each frame carries a `Guid` `Id` and `ThreadId`. `Exit-AwakeState` throws `CrossThreadAwakeExit` if invoked from another thread and `InvalidAwakeFrameOwnership` if the frame is not at the top of the thread's stack.
4. **Thread-Scoped `Module.OnRemove`:**
   - Unload cleanup restores and removes only the executing thread's stack entry.

---

## Consequences

- **Positive:** Nested `Invoke-WithAwake` calls compose safely without downgrading outer `DisplayRequired` locks, and concurrent runspaces exiting out of global LIFO order remain completely isolated.
- **Positive:** Ownership bugs (cross-thread disposal or out-of-order frame release) fail fast with deterministic `FullyQualifiedErrorId` values rather than silently corrupting thread state.
- **Trade-off:** `Get-AwakeStatus` reports `IsSessionActive` / `NestingDepth` for the calling thread's session while relying on `CallNtPowerInformation` (`OSSystemRequired` / `OSDisplayRequired`) to surface wake locks held by other threads or processes.
