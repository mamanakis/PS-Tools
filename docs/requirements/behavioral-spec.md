# PSAwake — Language-Agnostic Behavioral Specification

**Applicability:** This specification describes the source at this revision. For a released version, use the documentation at its release tag. The [module manifest](../../PSAwake.psd1) declares the module version.

**Target OS:** Microsoft Windows (x86 / x64 / ARM64 design targets; see [support and verification scope](../README.md#support-and-verification-scope) for what the release jobs actually test).<br>
**Privilege Level:** Standard unprivileged user (no Administrator elevation required)

This specification defines the **exact runtime behavior, Win32 FFI contracts, state machine, time-parsing algorithms, CLI/stream semantics, and conformance test vectors** required to build a functionally identical implementation in **any language** (Rust, Go, C#, C++, Python, PowerShell, etc.). See [SRS](srs.md) for requirement IDs and [Traceability Matrix](../verification/traceability-matrix.md) for verification mapping.

---

## 1. Win32 Native API Contract

Implementations MUST interact with the Windows Power Manager exclusively through official Win32 APIs and MUST NOT simulate keyboard or mouse input.

### 1.1 `kernel32.dll!SetThreadExecutionState`

Acquires, merges, and restores the calling OS thread's execution state.

| Property | Specification |
|---|---|
| **Library** | `kernel32.dll` |
| **Symbol** | `SetThreadExecutionState` |
| **Calling Convention** | `stdcall` (Windows C ABI) |
| **Parameter** | `esFlags: uint32` |
| **Return Value** | `uint32` — Previous thread execution state on success; `0` (`0x00000000`) on failure |

#### Bitmask Constants (`uint32`)

| Constant | Hex | Decimal | Meaning |
|---|---|---|---|
| `ES_SYSTEM_REQUIRED` | `0x00000001` | `1` | Forces the system to remain in the working state (prevents idle sleep). |
| `ES_DISPLAY_REQUIRED` | `0x00000002` | `2` | Forces the display to remain on (prevents display idle timeout). |
| `ES_AWAYMODE_REQUIRED` | `0x00000040` | `64` | Enables Away Mode (preserved if inherited on the thread; not requested by default). |
| `ES_CONTINUOUS` | `0x80000000` | `2147483648` | Persists the specified flags until the next `SetThreadExecutionState` call or thread exit. |

#### Derived Request Masks

| Mode | Bitwise Expression | Hex | Decimal |
|---|---|---|---|
| Baseline / Clear | `ES_CONTINUOUS` | `0x80000000` | `2147483648` |
| `SystemOnly` | `ES_CONTINUOUS \| ES_SYSTEM_REQUIRED` | `0x80000001` | `2147483649` |
| `System + Display` | `ES_CONTINUOUS \| ES_SYSTEM_REQUIRED \| ES_DISPLAY_REQUIRED` | `0x80000003` | `2147483651` |

### 1.2 `powrprof.dll!CallNtPowerInformation`

Queries the OS-wide aggregate execution state across all processes without requiring Administrator privileges.

| Property | Specification |
|---|---|
| **Library** | `powrprof.dll` |
| **Symbol** | `CallNtPowerInformation` |
| **Signature** | `int32 CallNtPowerInformation(int32 InformationLevel, void* InputBuffer, uint32 InputBufferLength, void* OutputBuffer, uint32 OutputBufferLength)` |
| **Arguments** | `InformationLevel = 16` (`SystemExecutionState`), `InputBuffer = NULL`, `InputBufferLength = 0`, `OutputBuffer = &out_flags (uint32*)`, `OutputBufferLength = 4` |
| **Success Condition** | Return value `== 0` (`STATUS_SUCCESS`) |
| **Bit Decoding** | `os_system_required = (out_flags & 0x01) != 0`<br>`os_display_required = (out_flags & 0x02) != 0`<br>`os_away_mode` remains `null`: this information level does not document an away-mode flag. |
| **Fallback** | If the call returns non-zero or is unavailable, both decoded OS status fields MUST be `null` / `None`. |

### 1.3 Thread Affinity & Runtime Requirements (Critical for Rust / Go / Runspaces)

`SetThreadExecutionState` is **per-OS-thread**. The lock is automatically revoked by Windows when the calling OS thread terminates, and restoring a lock from a *different* OS thread will fail to clear the original thread's lock.

| Target Runtime | Required Implementation Strategy |
|---|---|
| **PowerShell Runspaces** | Key lock stacks per thread (`ConcurrentDictionary<int, Stack<Frame>>` keyed by `CurrentManagedThreadId`) so concurrent runspaces never collide or corrupt global LIFO order. |
| **Go** | Call `runtime.LockOSThread()` before calling `SetThreadExecutionState` and `defer runtime.UnlockOSThread()` only *after* the final restore completes. |
| **Rust (Async / Tokio)** | Do **not** call `SetThreadExecutionState` on work-stealing async worker threads. Pin the lock lifecycle to a dedicated `std::thread::spawn` (or main thread) controlled via channels, and release in a `Drop` guard. |
| **C# / .NET** | Keep acquisition and restoration on the same thread (do not cross an `await` boundary without a single-threaded `SynchronizationContext`). |
| **All Languages** | Register a console control handler (`SetConsoleCtrlHandler` / `signal.Notify` / `ctrlc`) or `finally` guard so `Ctrl+C` (`SIGINT`) always unwinds and executes the restore step. |

### 1.4 Non-Windows Platform Behavior

On any non-Windows OS, native interop initialization MUST fail fast with error code `PlatformNotSupported` and MUST NOT be invoked during dry-run (`--dry-run` / `-WhatIf`) operations.

---

## 2. State Machine & Composable Per-Thread Lock Stacks

To support nested operations on the same thread, isolate concurrent threads/runspaces, and coexist with pre-existing thread locks set by external code, the runtime MUST maintain a thread-safe map of per-thread LIFO stacks (`stacks[thread_id]`).

### 2.1 Frame Data Model

| Field | Type | Description |
|---|---|---|
| `id` | `UUID` | Unique frame ownership token. |
| `thread_id` | `int` | Managed/OS thread ID owning the lock. |
| `previous_raw_state` | `uint32` | Exact Win32 mask returned by `SetThreadExecutionState` before this frame was applied. |
| `restore_pending` | `bool` | Cleanup is unresolved; retry it on the owning thread before another acquisition. |
| `effective_raw_state` | `uint32` | Active Win32 mask after bitwise-OR merging. |
| `mode` | `string` | `"System + Display"` if `(effective_raw_state & 0x02) != 0`, else `"SystemOnly"`. |
| `source_command` | `string` | Originating command name (e.g., `"start"` / `"Start-Awake"`, `"exec"` / `"Invoke-WithAwake"`). |
| `operation_name` | `string?` | Safe human-readable label (never raw secret code). |
| `started_at` | `DateTimeOffset` | Timestamp when the frame was acquired. |
| `target_end_time` | `DateTimeOffset?` | Target end instant for timed runs; `null` for indefinite or workload-scoped runs. |

### 2.2 Acquisition Algorithm (`enter_awake_state`)

1. Read the current thread's stack. While the top frame is `restore_pending`, release it using §2.3. If restoration still fails, report `RestoreExecutionStateFailed` and do not begin a new acquisition.
2. Compute `requested_flags`: `0x80000003` if `display_on` is true, otherwise `0x80000001`.
3. Compute `effective_flags = requested_flags | parent.effective_raw_state` when a parent frame exists, or `requested_flags` otherwise. This prevents an inner request from dropping its parent's display request.
4. Call `prev = SetThreadExecutionState(effective_flags)`. If `prev == 0`, report `SetExecutionStateFailed` without adding a frame.
5. Compute `merged_flags = effective_flags | (prev & 0x80000043)` to preserve the supported flags previously set on this thread. If this adds any flags, call `SetThreadExecutionState(merged_flags)`.
   - If the merge fails, attempt rollback with `SetThreadExecutionState(prev | ES_CONTINUOUS)`.
   - If rollback also fails, retain a `restore_pending` frame on this thread with `previous_raw_state = prev` and the flags from the first successful call. Status reports `Restore pending`; a later same-thread acquisition retries cleanup before asking for new flags.
   - Report `MergeExecutionStateFailed` in either rollback outcome. Do not start the workload.
6. On success, push a non-pending frame with a new ID, the owning thread ID, `previous_raw_state = prev`, and `effective_raw_state = merged_flags`. Return the frame token.

### 2.3 Release Algorithm (`exit_awake_state(frame)`)

1. Require a frame token. If its owner is not the current thread, report `CrossThreadAwakeExit`.
2. Find its ID from the top of this thread's stack without skipping any live child. Only completed children with pending cleanup may precede the matching frame.
3. If the frame is missing or a live child blocks it, report `InvalidAwakeFrameOwnership`.
4. Mark the frame as awaiting confirmed restoration. Restore its prior raw state with `ES_CONTINUOUS` on the acquiring thread, retrying once on failure.
5. On success, pop the frame and remove the thread entry when empty. Outer unwind may remove already-completed children with unresolved restoration along with the outer frame, but never skip a live child.
6. On continued failure keep the recovery frame, report `RestoreExecutionStateFailed`, and allow a subsequent acquisition on the same thread to recover it before opening a new frame. Status can report `Restore pending`.
7. **Exception Isolation Rule:** When called from a `finally` / `defer` / `Drop` block while unwinding a workload error, a restoration failure MUST NEVER overwrite or suppress the primary workload error.

### 2.4 Shutdown / Unload Cleanup

On module unload or graceful thread teardown, inspect **only the executing thread's** `stack` (`stacks[current_thread_id()]`). If non-empty, attempt to restore the bottom-most frame's `previous_raw_state` with `ES_CONTINUOUS`, retry once if needed, and remove that thread’s stack entry only on success.

---

## 3. Command & Functional Contracts

### 3.1 Timed / Indefinite Keep-Alive (`Start-Awake` / `start`)

| Input | Type | Default | Rules |
|---|---|---|---|
| `hours` | `int >= 0` | `0` | Mutually exclusive with `until`. |
| `minutes` | `int >= 0` | `0` | Mutually exclusive with `until`. |
| `seconds` | `int >= 0` | `0` | Mutually exclusive with `until`. |
| `until` | `string` | `null` | Mutually exclusive with `hours`/`minutes`/`seconds`. |
| `process_id` | `int > 0` | `null` | Mutually exclusive with duration and `until`; reject self-binding. Open a wait-only handle before acquisition, release on its signal or cancellation, and dispose it without stopping the target. |
| `background` | `bool` | `false` | Use a detached worker and return a request snapshot after acquisition. |
| `name` | `string?` | `null` | Optional non-sensitive label for request status. |
| `display_on` | `bool` | `false` | Adds `ES_DISPLAY_REQUIRED`. |
| `allow_display_off_while_locked` | `bool` | `false` | Requires `display_on`; adjust only this frame’s display contribution, preserving inherited flags, on the owning thread. |
| `no_progress` | `bool` | `false` | Disables progress indicator during timed runs. |
| `quiet` | `bool` | `false` | Suppresses informational banners. |
| `dry_run` (`-WhatIf`) | `bool` | `false` | Validates inputs and prints planned action without loading Win32 interop or mutating OS state. |

**Execution Rules:**
- If neither `until` nor `process_id` is specified and duration components are all zero, run until canceled (`Ctrl+C` in foreground, `Stop-Awake` in background).
- For background mode, resolve `until` to a UTC instant before handoff and carry the observed process creation time when binding a PID. The worker revalidates a process identity before acquiring its retained handle. Fixed durations still begin at acquisition. No worker starts for a dry run.
- Acquire the Win32 execution state before waiting. In lock-aware mode query at startup and during the wait. Unknown state at startup defaults to the normal display request; later unknown results retain the last known state. Write the execution state on the owner thread only if the effective mask changes. Do not reapply after completion.
- For a fixed duration, measure elapsed time from acquisition with a monotonic clock and report a projected wall-clock `target_end_time`. Use the monotonic deadline for remaining status and progress. For `until`, compare wall-clock UTC directly with the resolved instant. Before sleeping, re-sample the applicable clock and request no more than the earlier of the next poll and the remaining time rounded up to a millisecond. Do not sleep if the deadline has already passed.
- Call `exit_awake_state(frame)` in a `finally` / `defer` / `Drop` block, before progress teardown.

### 3.2 Scoped Workload Execution (`Invoke-WithAwake` / `exec`)

| Input | Type | Default | Rules |
|---|---|---|---|
| `workload` / `file_path` | callable or path | required | Executes either an inline closure/command or a validated file path. |
| `args` | `list<string\|any>` | `[]` | Forwarded verbatim to the workload. |
| `name` | `string?` | `null` | Safe label used in logs and dry-run output. |
| `display_on` | `bool` | `false` | Adds `ES_DISPLAY_REQUIRED`. |
| `quiet` | `bool` | `false` | Suppresses informational banners. |
| `dry_run` (`-WhatIf`) | `bool` | `false` | Validates `file_path` and prints planned action without executing or loading Win32 interop. |

**Execution Rules:**
- **Strict File Validation (before acquiring lock):**
  1. Path MUST exist on disk (else error matching `Cannot find`).
  2. Path MUST NOT be a directory (else error matching `directory`).
  3. Extension (case-insensitive) MUST be in `{.ps1, .cmd, .bat, .exe, .com}` (else error matching `Unsupported file extension`).
- **Message labels:** Implementation-generated status and dry-run messages MUST use `name` (or the leaf filename for `file_path`, or a generic label like `"ScriptBlock"`) and MUST NOT print inline workload source. This does not redact caller input or the workload's own output.
- **Output & Exit Code Passthrough:** Forward the workload's stdout/pipeline output unmodified and preserve the child process's exit code verbatim. Attempt restoration as in [the release algorithm](#23-release-algorithm-exit_awake_stateframe) and propagate the original workload error even if restoration fails.

#### Brokered launch mode

1. Validate the literal path or absolute non-file URI and optional executable argument string. Compile the optional process-name regex with invariant case-insensitive defaults and a 50 ms match budget. Dry run does not invoke native interop, enumerate processes, or launch.
2. Acquire the usual thread-owned frame. Require a local Windows user session, take the session-only baseline by `(PID, UTC start time)`, and activate the original target through the shell with no elevation. Record launch time immediately before activation.
3. Poll session-local snapshots for the configured monotonic duration (15 seconds by default, range 1–120); the poll interval is 750 ms by default (range 250–2,000). Ignore the calling process. At resolution, classify surviving rows against the baseline and a one-second launch-time tolerance. Hide known noisy new helpers when no explicit regex is used. No raw command lines are read.
4. `Never` (default) cannot prompt; `Auto` permits unresolved cases to show the picker only in a supported console; `Always` requires that console and forces selection. Automatic binding defaults to one live new explicit-regex match. If existing-process reuse is enabled, accept a single verified baseline match when no viable new match remains. Serialize launch and discovery for reuse-enabled calls within the current user and Windows session, not the steady-state wait. Rescan repeats bounded discovery against the same baseline without relaunch. Foreground picker selection can also choose existing rows; cancellation is a clean return.
5. Reverify session and start time around wait-handle acquisition. Wait on the selected handles until the last exit, without reopening PIDs during steady state. Dispose the handles and restore the caller's frame on all exits. Foreground launch reports matched names and PIDs on the Information stream unless quiet. In background mode the worker owns the frame and opens the target with the picker disabled, then returns a request snapshot after attachment. Independent requests can watch the same retained process identity. This is process lifetime, not a protocol-connection liveness contract.

### 3.3 Status Inspection (`Get-AwakeStatus` / `status`)

By default, returns a structured status record for the calling thread (or boolean `is_session_active` when `quiet == true`). The boolean indicates a tracked frame, including pending restoration, not the state of external OS processes. A quiet call does not query the OS.

#### Base Fields (13)

| Field | Type | Inactive Value |
|---|---|---|
| `process_id` | `int` | Current PID |
| `is_session_active` | `bool` | `false` |
| `nesting_depth` | `int` | `0` |
| `session_mode` | `string` | `"Inactive"` |
| `source_command` | `string?` | `null` |
| `operation_name` | `string?` | `null` |
| `started_at` | `DateTime?` | `null` |
| `target_end_time` | `DateTime?` | `null` |
| `remaining` | `Duration?` | `null` |
| `elapsed` | `Duration?` | `null` |
| `os_system_required` | `bool?` | From `CallNtPowerInformation` (or `null` if unavailable) |
| `os_display_required` | `bool?` | From `CallNtPowerInformation` (or `null` if unavailable) |
| `os_away_mode` | `bool?` | `null` (compatibility field; not reported by the documented API) |

For a fixed duration, compute `remaining` from the monotonic deadline and current monotonic time. Its projected wall-clock `target_end_time` is for display and does not drive the countdown. For `until`, subtract current wall-clock UTC from the resolved deadline. Round positive remaining values up to whole seconds, report zero after expiry, and report `null` when no timed deadline is present.

Sample `elapsed` from the monotonic clock when the status is collected, sharing the same monotonic sample used for a fixed duration's `remaining`. Reading a saved record does not update either field.

#### Computed Fields (4)

| Field | Definition |
|---|---|
| `is_any_awake` | `is_session_active \|\| os_system_required == true \|\| os_display_required == true` |
| `is_indefinite` | `is_session_active && target_end_time == null` |
| `remaining_formatted` | If `!is_session_active` -> `"-"`; else if `target_end_time == null` -> `"Indefinite"`; else `format_duration(remaining)` |
| `prompt_badge` | If `is_session_active && session_mode == "System + Display"` -> `"[AWAKE+DISP]"`<br>Else if `is_session_active` -> `"[AWAKE]"`<br>Else if `os_display_required == true` -> `"[OS:AWAKE+DISP]"`<br>Else if `os_system_required == true` -> `"[OS:AWAKE]"`<br>Else `""` |

### 3.4 Published requests and cancellation (`Get-AwakeStatus -Requests`, `Stop-Awake`)

- `-Requests` is a separate listing mode, not an OS power query. It reads published process-bound foreground and background snapshots scoped to the current Windows user and session. It validates the request ID and owner PID, creation time, and session. Unreadable or stale records are ignored. `-Quiet` remains a separate calling-thread-only mode.
- Each row carries `Id`, `Name`, `Mode`, `SourceCommand`, `DisplayOn`, `OwnerProcessId`, `TargetEndTime`, `Remaining`, `Processes`, and `WaitingOn`. `Processes` contains process name/PID pairs; `WaitingOn` is a display string. `Remaining` is computed on read from the appropriate deadline and is null for untimed requests.
- Cancel only a selected background request by ID or via a supported interactive picker. Preview or confirm before signaling. A request-specific marker tells the worker to release its own state. Confirm the verified worker's exit within a bounded wait; do not terminate the watched process. A shared watched PID does not tie the lifetime of one request to cancellation of the other.

---

## 4. Time Parsing & Duration Formatting Algorithms

### 4.1 `resolve_until(input, now, tz) -> DateTimeOffset`

All parsing MUST be deterministic across locales/cultures (using invariant/Gregorian parsing for ISO formats and standard `HH:mm`, `HH:mm:ss`, `h:mm tt` formats).

1. **Explicit Offset / ISO-8601 (`Z` or `[+-]HH:mm`):**
   - Require a complete ISO-style date and clock time followed by the offset. Parse as an unambiguous `DateTimeOffset`; never fill in a missing date or time.
   - Compare by UTC instant and display the offset in effect in `tz` at that instant.
   - If `instant <= now`, throw `PastUntilTimestamp`.
   - Return `instant`.
2. **Time-Only String** (e.g., `"17:00"`, `"21:30"`, `"17:00:00"`, `"5:30 PM"`, `"00:00"`):
   - Extract wall-clock `(hour, minute, second)`. Reject out-of-range values (`hour > 23`, `"13:30 PM"`, etc.) with `InvalidUntilFormat`.
   - Convert `now` into `tz` (`now_in_tz = convert_time(now, tz)`) and anchor to `now_in_tz.date` (NOT raw `now.date`, which could differ across UTC/local midnight boundaries).
   - If a candidate occurs twice, select the earliest instant `> now`. If no candidate is in the future, add **1 calendar day** (preserving the wall-clock hour across DST transitions, leap years, and Dec 31 -> Jan 1). If today's candidate is nonexistent, roll forward only if the local clock has already passed it.
   - If `tz.is_invalid_time(candidate)` (spring-forward DST gap), throw `InvalidDstUntilTime`.
   - Return `DateTimeOffset` with the timezone offset valid for that candidate date.
3. **Full Local Date/Time** (no explicit offset, e.g., `"2027-02-01 17:00"`):
   - Require both date and clock time. Accept ISO-style local timestamps (space or `T` separator) or standard full local date/time formats. Reject missing components or invalid calendar dates such as `"2026-02-29 12:00"` with `InvalidUntilFormat`.
   - If `tz.is_invalid_time(candidate)`, throw `InvalidDstUntilTime`.
   - Convert to `DateTimeOffset` in `tz`. Use standard time if the local clock time is ambiguous.
   - If `candidate <= now`, throw `PastUntilTimestamp` (NEVER roll forward full timestamps).
   - Return `candidate`.
4. **Anything Else:** Throw `InvalidUntilFormat`.

### 4.2 `format_duration(duration, include_ms) -> string`

- Clamp negative durations to `0`.
- Let `days = floor(total_seconds / 86400)`, `hh = (hours % 24)`, `mm = minutes`, `ss = seconds`, `ff = floor(milliseconds / 10)`.
- Format using ASCII digits (invariant culture):
  - If `days > 0`: `"{days}d {hh:02}:{mm:02}:{ss:02}"` (+ `".{ff:02}"` if `include_ms`).
  - Else: `"{hh:02}:{mm:02}:{ss:02}"` (+ `".{ff:02}"` if `include_ms`).

---

## 5. Error Code Contract

| Error ID | Severity | Trigger Condition |
|---|---|---|
| `PlatformNotSupported` | Fatal | Running on non-Windows OS |
| `InvalidUntilFormat` | Fatal | Unparseable `until` string, invalid calendar date, or invalid clock |
| `PastUntilTimestamp` | Fatal | Full date/time or ISO-8601 `until` is `<= now` |
| `InvalidDstUntilTime` | Fatal | Local `until` falls inside a DST spring-forward non-existent gap |
| `SetExecutionStateFailed` | Fatal | `SetThreadExecutionState` returns `0` during acquisition |
| `MergeExecutionStateFailed` | Fatal | `SetThreadExecutionState` returns `0` during external-flag merge (after best-effort rollback to `previous_raw_state`) |
| `CrossThreadAwakeExit` | Fatal | `exit_awake_state` called from a thread other than `frame.thread_id` |
| `InvalidAwakeFrameOwnership` | Fatal | `exit_awake_state` called with a frame token that is not at the top of the current thread's stack |
| `AwakeInvalidLaunchTarget` | Fatal | Target is not a supported literal file or non-file absolute URI. |
| `AwakeInvalidLaunchArguments` | Fatal | Launch arguments supplied for a shortcut or URI. |
| `AwakeInvalidProcessNameRegex` | Fatal | Invalid process-name regex. |
| `AwakeProcessNameRegexTimeout` | Fatal | Process-name regex exceeds 50 ms per match. |
| `AwakeShellLaunchFailed` | Fatal | Windows could not open the target. |
| `AwakeLaunchRequiresUserSession` | Fatal | No local Windows user session. |
| `AwakeLaunchPickerUnavailable` | Fatal | Always was requested without a supported interactive console. |
| `AwakeLaunchUnresolved` | Fatal | No unique eligible match, or the selected identity could not be opened, and no picker is available. |
| `AwakeReuseRequiresRegex` | Fatal | -ReuseExistingProcess was supplied without -ProcessNameRegex. |
| `AwakeBackgroundRequiresNoPicker` | Fatal | A background launch requested a picker other than Never. |
| `AwakeLaunchBusy` | Fatal | The reuse-enabled discovery gate did not become available before the wait limit. No target was opened. |
| `AwakeBackgroundRequestNotFound` | Fatal | No active background request with that ID is visible to this user and session. |
| `AwakeStopPending` | Fatal | Cancellation was sent but worker exit was not confirmed within the wait limit. |
| `RestoreExecutionStateFailed` | Non-fatal during public command cleanup | `SetThreadExecutionState` returns `0` on both release attempts; the frame remains pending |

---

## 6. Conformance Test Vector Matrix

Any conforming reimplementation (Rust, Go, C#, etc.) MUST pass all vectors below using mocked Win32 FFI and an injectable clock/timezone.

### 6.1 Win32 State, Ownership & Nesting Vectors

| Case | Initial Thread State | Action | Expected `SetThreadExecutionState` Call Sequence / Outcome |
|---|---|---|---|
| **Single timed `-DisplayOn`** | `0x80000001` | `start --seconds 2 --display-on` | `[0x80000003, 0x80000001]` (exactly 2 calls) |
| **Nested outer Display + inner System** | `0x80000000` | Outer `exec --display-on` -> Inner `exec` | `[0x80000003, 0x80000003, 0x80000003, 0x80000000]` |
| **External pre-existing Display lock** | `0x80000002` | `exec` (SystemOnly) | `[0x80000001, 0x80000003, 0x80000002]` (3 calls: attempt, merge, restore) |
| **External merge fails (`0` on 2nd call)** | `0x80000002` | `exec` (SystemOnly), 2nd call returns `0` | `[0x80000001, 0x80000003, 0x80000002]` + throws `MergeExecutionStateFailed` |
| **External merge and rollback fail (`0` on 2nd and 3rd calls)** | `0x80000002` | `exec` (SystemOnly), then `exec --display-on` on the same thread | First: `[0x80000001, 0x80000003, 0x80000002]` + `MergeExecutionStateFailed` and `Restore pending`. Second: `[0x80000002, 0x80000003, 0x80000002]` (recover, acquire, release); status is then inactive. |
| **Cross-thread frame exit** | Any | Thread B calls `exit_awake_state(frame_from_A)` | `[]` (0 calls) + throws `CrossThreadAwakeExit` |
| **Non-top / orphan frame exit** | Any | Thread A calls `exit_awake_state(orphan_frame)` | `[]` (0 calls) + throws `InvalidAwakeFrameOwnership` |
| **Dry-run (`--dry-run` / `-WhatIf`)** | Any | `start --minutes 30 --dry-run` | `[]` (0 calls; interop not initialized) |
| **Workload error + restore returns `0`** | `0x80000000` | `exec` throws `"Primary Failure"`, restore fails | Caller receives `"Primary Failure"` (not masked) |

### 6.2 `resolve_until` Vectors

| `now` | `tz` | `until` | Expected Output / Error |
|---|---|---|---|
| `2026-12-13T18:00:00-07:00` | UTC-7 | `"17:00"` | `2026-12-14T17:00:00-07:00` |
| `2026-12-13T18:00:00-07:00` | UTC-7 | `"21:30"` | `2026-12-13T21:30:00-07:00` |
| `2026-12-14T02:00:00Z` | Mountain Standard Time (`-07:00`) | `"21:00"` | `2026-12-13T21:00:00-07:00` (anchors to MST local date Dec 13) |
| `2026-12-13T23:59:59.950+00:00` | UTC | `"00:00"` | `2026-12-14T00:00:00+00:00` (+50ms) |
| `2026-12-14T00:00:00.000+00:00` | UTC | `"00:00"` | `2026-12-15T00:00:00+00:00` (+24h) |
| `2026-12-31T23:45:00-07:00` | UTC-7 | `"00:15"` | `2027-01-01T00:15:00-07:00` |
| `2028-02-28T23:00:00Z` | UTC | `"01:00"` | `2028-02-29T01:00:00Z` (leap year) |
| `2026-02-28T23:00:00Z` | UTC | `"01:00"` | `2026-03-01T01:00:00Z` (non-leap year) |
| `2026-02-01T10:00:00Z` | UTC | `"2026-02-29 12:00"` | Error: `InvalidUntilFormat` |
| `2026-02-01T10:00:00Z` | UTC | `"2099-01-01"` | Error: `InvalidUntilFormat` (missing clock time) |
| `2026-02-01T10:00:00Z` | UTC | `"17:00Z"` | Error: `InvalidUntilFormat` (missing date) |
| `2026-02-01T10:00:00Z` | UTC | `"25:00"` | Error: `InvalidUntilFormat` |
| `2026-02-01T10:00:00Z` | UTC | `"13:30 PM"` | Error: `InvalidUntilFormat` |
| `2026-12-13T18:00:00-07:00` | UTC-7 | `"2026-12-14T02:00:00Z"` | `2026-12-13T19:00:00-07:00` (+1h) |
| `2026-12-13T18:00:00-07:00` | UTC-7 | `"2026-12-14T07:30:00+05:30"` | `2026-12-13T19:00:00-07:00` (+1h) |
| `2026-12-13T18:00:00-07:00` | UTC-7 | `"2026-12-14T00:30:00Z"` | Error: `PastUntilTimestamp` |
| `2026-03-08T01:00:00-07:00` | Mountain Standard Time | `"2026-03-08 02:30"` | Error: `InvalidDstUntilTime` |
| `2026-03-08T01:30:00-07:00` | Mountain Standard Time | `"02:30"` | Error: `InvalidDstUntilTime` |
| `2026-10-31T18:00:00-06:00` | Mountain Standard Time | `"17:00"` | `2026-11-01T17:00:00-07:00` (25 real hours) |

### 6.3 `format_duration` Vectors

| Duration | `include_ms` | Expected Output |
|---|---|---|
| `23h 30m 00s` | `false` | `"23:30:00"` |
| `24h 00m 00s` | `false` | `"1d 00:00:00"` |
| `25h 00m 00s` | `false` | `"1d 01:00:00"` |
| `25h 00m 00s` | `true` | `"1d 01:00:00.00"` |
| `48h 00m 00s` | `false` | `"2d 00:00:00"` |
