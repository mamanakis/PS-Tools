# PSAwake — Language-Agnostic Behavioral Specification

**Spec Version:** 2.1.0  
**Target OS:** Microsoft Windows (x86 / x64 / ARM64)  
**Privilege Level:** Standard unprivileged user (no Administrator elevation required)

This specification defines the **exact runtime behavior, Win32 FFI contracts, state machine, time-parsing algorithms, CLI/stream semantics, and conformance test vectors** required to build a functionally identical implementation in **any language** (Rust, Go, C#, C++, Python, PowerShell, etc.).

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
| `ES_AWAYMODE_REQUIRED` | `0x00000040` | `64` | Enables Away Mode (read-only in status queries; not requested by default). |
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
| **Bit Decoding** | `os_system_required = (out_flags & 0x01) != 0`<br>`os_display_required = (out_flags & 0x02) != 0`<br>`os_away_mode = (out_flags & 0x40) != 0` |
| **Fallback** | If the call returns non-zero or is unavailable, all three OS status fields MUST be `null` / `None`. |

### 1.3 Thread Affinity & Runtime Requirements (Critical for Rust / Go)

`SetThreadExecutionState` is **per-OS-thread**. The lock is automatically revoked by Windows when the calling OS thread terminates, and restoring a lock from a *different* OS thread will fail to clear the original thread's lock.

| Target Runtime | Required Implementation Strategy |
|---|---|
| **Go** | Call `runtime.LockOSThread()` before calling `SetThreadExecutionState` and `defer runtime.UnlockOSThread()` only *after* the final restore completes. |
| **Rust (Async / Tokio)** | Do **not** call `SetThreadExecutionState` on work-stealing async worker threads. Pin the lock lifecycle to a dedicated `std::thread::spawn` (or main thread) controlled via channels, and release in a `Drop` guard. |
| **C# / .NET** | Keep acquisition and restoration on the same thread (do not cross an `await` boundary without a single-threaded `SynchronizationContext`). |
| **All Languages** | Register a console control handler (`SetConsoleCtrlHandler` / `signal.Notify` / `ctrlc`) so `Ctrl+C` (`SIGINT`) and `Ctrl+Break` always unwind and execute the restore step before process exit. |

### 1.4 Non-Windows Platform Behavior

On any non-Windows OS, native interop initialization MUST fail fast with error code `PlatformNotSupported` and MUST NOT be invoked during dry-run (`--dry-run` / `-WhatIf`) operations.

---

## 2. State Machine & Composable Lock Stack

To support nested operations on the same thread and coexist with pre-existing thread locks set by external code, the runtime MUST maintain a thread-local (or session-local) LIFO stack of lock frames.

### 2.1 Frame Data Model

| Field | Type | Description |
|---|---|---|
| `id` | `UUID` | Unique frame identifier. |
| `thread_id` | `int` | Managed/OS thread ID owning the lock. |
| `previous_raw_state` | `uint32` | Exact Win32 mask returned by `SetThreadExecutionState` before this frame was applied. |
| `effective_raw_state` | `uint32` | Active Win32 mask after bitwise-OR merging. |
| `mode` | `string` | `"System + Display"` if `(effective_raw_state & 0x02) != 0`, else `"SystemOnly"`. |
| `source_command` | `string` | Originating command name (e.g., `"start"` / `"Start-Awake"`, `"exec"` / `"Invoke-WithAwake"`). |
| `operation_name` | `string?` | Safe human-readable label (never raw secret code). |
| `started_at` | `DateTimeOffset` | Timestamp when the frame was acquired. |
| `target_end_time` | `DateTimeOffset?` | Target end instant for timed runs; `null` for indefinite or workload-scoped runs. |

### 2.2 Acquisition Algorithm (`enter_awake_state`)

1. Compute `requested_flags`:
   - `0x80000003` if `display_on == true`
   - `0x80000001` if `display_on == false`
2. If `stack` is **non-empty**:
   - Let `parent = stack.peek()`.
   - Compute `effective_flags = parent.effective_raw_state | requested_flags` (prevents inner `SystemOnly` from downgrading an outer `DisplayRequired` lock).
   - Call `prev = SetThreadExecutionState(effective_flags)`.
   - If `prev == 0`, fail immediately with `SetExecutionStateFailed`.
   - Push frame (`previous_raw_state = prev`, `effective_raw_state = effective_flags`).
3. If `stack` is **empty**:
   - Call `prev = SetThreadExecutionState(requested_flags)`.
   - If `prev == 0`, fail immediately with `SetExecutionStateFailed`.
   - Compute `merged_flags = prev | requested_flags`.
   - If `merged_flags != requested_flags` (an external caller already held a stronger flag such as `0x80000002` on this thread):
     - Call `second = SetThreadExecutionState(merged_flags)`.
     - If `second == 0`, fail immediately with `MergeExecutionStateFailed`.
     - Set `effective_flags = merged_flags`.
   - Else:
     - Set `effective_flags = requested_flags`.
   - Push frame (`previous_raw_state = prev`, `effective_raw_state = effective_flags`).

### 2.3 Release Algorithm (`exit_awake_state`)

1. If `stack` is empty, return immediately (no-op).
2. `frame = stack.pop()`.
3. Call `res = SetThreadExecutionState(frame.previous_raw_state)`.
4. If `res == 0`, emit a non-fatal diagnostic error (`RestoreExecutionStateFailed`).
5. **Exception Isolation Rule:** When called from a `finally` / `defer` / `Drop` block while unwinding a workload error, a restoration failure MUST NEVER overwrite or suppress the primary workload error.

### 2.4 Shutdown / Unload Cleanup

On module unload or graceful process teardown, if `stack` is non-empty, unwind to the bottom-most frame's `previous_raw_state`, invoke `SetThreadExecutionState(baseline)` best-effort, and clear `stack`.

---

## 3. Command & Functional Contracts

### 3.1 Timed / Indefinite Keep-Alive (`Start-Awake` / `start`)

| Input | Type | Default | Rules |
|---|---|---|---|
| `hours` | `int >= 0` | `0` | Mutually exclusive with `until`. |
| `minutes` | `int >= 0` | `0` | Mutually exclusive with `until`. |
| `seconds` | `int >= 0` | `0` | Mutually exclusive with `until`. |
| `until` | `string` | `null` | Mutually exclusive with `hours`/`minutes`/`seconds`. |
| `display_on` | `bool` | `false` | Adds `ES_DISPLAY_REQUIRED`. |
| `no_progress` | `bool` | `false` | Disables progress indicator during timed runs. |
| `quiet` | `bool` | `false` | Suppresses informational banners. |
| `dry_run` (`-WhatIf`) | `bool` | `false` | Validates inputs and prints planned action without loading Win32 interop or mutating OS state. |

**Execution Rules:**
- If `until` is omitted and `hours == 0 && minutes == 0 && seconds == 0`, run **indefinitely** until interrupted (`Ctrl+C`).
- Acquire the Win32 execution state **exactly once** before entering the sleep loop (never poll `SetThreadExecutionState` inside the loop).
- For timed runs, compute `target_end_time` as an unambiguous instant (`DateTimeOffset` / UTC-anchored timestamp) so countdown duration remains exact across DST fall-back clock jumps.
- Sleep in short intervals (e.g., `<= 1s`), updating progress (unless `no_progress`) until `now >= target_end_time`.
- Always call `exit_awake_state` in a `finally` / `defer` / `Drop` block.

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
- **Secret Redaction:** Logs and dry-run messages MUST use `name` (or the leaf filename for `file_path`, or a generic label like `"ScriptBlock"`) and MUST NEVER print inline command/script source text.
- **Output & Exit Code Passthrough:** Forward the workload's stdout/pipeline output unmodified, preserve the child process's exit code verbatim, and propagate any workload error unchanged after restoring power state.

### 3.3 Status Inspection (`Get-AwakeStatus` / `status`)

Returns a structured status record (or boolean `is_session_active` when `quiet == true`).

#### Base Fields (12)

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
| `remaining` | `Duration?` | `null` (if active with `target_end_time`, clamped to `max(0, target_end_time - now)`) |
| `os_system_required` | `bool?` | From `CallNtPowerInformation` (or `null` if unavailable) |
| `os_display_required` | `bool?` | From `CallNtPowerInformation` (or `null` if unavailable) |
| `os_away_mode` | `bool?` | From `CallNtPowerInformation` (or `null` if unavailable) |

#### Computed Fields (5)

| Field | Definition |
|---|---|
| `is_any_awake` | `is_session_active \|\| os_system_required == true \|\| os_display_required == true \|\| os_away_mode == true` |
| `is_indefinite` | `is_session_active && target_end_time == null` |
| `elapsed` | `now - started_at` if `is_session_active && started_at != null`, else `null` |
| `remaining_formatted` | If `!is_session_active` -> `"-"`; else if `target_end_time == null` -> `"Indefinite"`; else `format_duration(remaining)` |
| `prompt_badge` | If `is_session_active && session_mode == "System + Display"` -> `"[AWAKE+DISP]"`<br>Else if `is_session_active` -> `"[AWAKE]"`<br>Else if `os_display_required == true` -> `"[OS:AWAKE+DISP]"`<br>Else if `os_system_required == true \|\| os_away_mode == true` -> `"[OS:AWAKE]"`<br>Else `""` |

---

## 4. Time Parsing & Duration Formatting Algorithms

### 4.1 `resolve_until(input, now, tz) -> DateTimeOffset`

All parsing MUST be deterministic across locales/cultures (using invariant/Gregorian parsing for ISO formats and standard `HH:mm`, `HH:mm:ss`, `h:mm tt` formats).

1. **Explicit Offset / ISO-8601 (`Z` or `[+-]HH:mm`):**
   - Parse as an unambiguous `DateTimeOffset`.
   - Convert to `now`'s timezone/offset for display if desired, comparing by UTC instant.
   - If `instant <= now`, throw `PastUntilTimestamp`.
   - Return `instant`.
2. **Time-Only String** (e.g., `"17:00"`, `"21:30"`, `"17:00:00"`, `"5:30 PM"`, `"00:00"`):
   - Extract wall-clock `(hour, minute, second)`. Reject out-of-range values (`hour > 23`, `"13:30 PM"`, etc.) with `InvalidUntilFormat`.
   - Anchor to `now.date` in `tz`.
   - If the resulting local wall-clock instant is `<= now`, add **1 calendar day** (preserving the wall-clock hour across DST transitions, leap years, and Dec 31 -> Jan 1).
   - If `tz.is_invalid_time(candidate)` (spring-forward DST gap), throw `InvalidDstUntilTime`.
   - Return `DateTimeOffset` with the timezone offset valid for that candidate date.
3. **Full Local Date/Time** (no explicit offset, e.g., `"2027-02-01 17:00"`):
   - Parse date and time (reject invalid calendar dates such as `"2026-02-29 12:00"` with `InvalidUntilFormat`).
   - If `tz.is_invalid_time(candidate)`, throw `InvalidDstUntilTime`.
   - Convert to `DateTimeOffset` in `tz`.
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
| `MergeExecutionStateFailed` | Fatal | `SetThreadExecutionState` returns `0` during external-flag merge |
| `RestoreExecutionStateFailed` | Non-Fatal | `SetThreadExecutionState` returns `0` during release |

---

## 6. Conformance Test Vector Matrix

Any conforming reimplementation (Rust, Go, C#, etc.) MUST pass all vectors below using mocked Win32 FFI and an injectable clock/timezone.

### 6.1 Win32 State & Nesting Vectors

| Case | Initial Thread State | Action | Expected `SetThreadExecutionState` Call Sequence |
|---|---|---|---|
| **Single timed `-DisplayOn`** | `0x80000001` | `start --seconds 2 --display-on` | `[0x80000003, 0x80000001]` (exactly 2 calls) |
| **Nested outer Display + inner System** | `0x80000000` | Outer `exec --display-on` -> Inner `exec` | `[0x80000003, 0x80000003, 0x80000003, 0x80000000]` |
| **External pre-existing Display lock** | `0x80000002` | `exec` (SystemOnly) | `[0x80000001, 0x80000003, 0x80000002]` (3 calls: attempt, merge, restore) |
| **Dry-run (`--dry-run` / `-WhatIf`)** | Any | `start --minutes 30 --dry-run` | `[]` (0 calls; interop not initialized) |
| **Workload error + restore returns `0`** | `0x80000000` | `exec` throws `"Primary Failure"`, restore fails | Caller receives `"Primary Failure"` (not masked) |

### 6.2 `resolve_until` Vectors

| `now` | `tz` | `until` | Expected Output / Error |
|---|---|---|---|
| `2026-12-13T18:00:00-07:00` | UTC-7 | `"17:00"` | `2026-12-14T17:00:00-07:00` |
| `2026-12-13T18:00:00-07:00` | UTC-7 | `"21:30"` | `2026-12-13T21:30:00-07:00` |
| `2026-12-13T23:59:59.950+00:00` | UTC | `"00:00"` | `2026-12-14T00:00:00+00:00` (+50ms) |
| `2026-12-14T00:00:00.000+00:00` | UTC | `"00:00"` | `2026-12-15T00:00:00+00:00` (+24h) |
| `2026-12-31T23:45:00-07:00` | UTC-7 | `"00:15"` | `2027-01-01T00:15:00-07:00` |
| `2028-02-28T23:00:00Z` | UTC | `"01:00"` | `2028-02-29T01:00:00Z` (leap year) |
| `2026-02-28T23:00:00Z` | UTC | `"01:00"` | `2026-03-01T01:00:00Z` (non-leap year) |
| `2026-02-01T10:00:00Z` | UTC | `"2026-02-29 12:00"` | Error: `InvalidUntilFormat` |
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
