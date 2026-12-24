# ADR-001: Official Win32 Interop via Lazy Inline C# Over Synthetic Input

- **Status:** Accepted
- **Related Requirements:** `FR-01`, `NFR-01`, `NFR-02`, `NFR-03`

---

## Context

Many PowerShell keep-alive snippets simulate keyboard presses (`WScript.Shell` `SendKeys('{F15}')` or `{SCROLLLOCK}`) or mouse movement (`user32.dll!SendInput`) inside a polling loop. In enterprise and developer environments, synthetic input:

1. Interferes with active foreground applications, full-screen media, terminal input, and remote desktop sessions.
2. Triggers Endpoint Detection and Response (EDR) heuristics monitoring synthetic HID injection.
3. Requires continuous loop polling every few seconds.

Additionally, shipping precompiled `.dll` binaries complicates source auditing, code signing, and cross-architecture support (`x86`, `x64`, `ARM64`) across Windows PowerShell 5.1 (`.NET Framework 4.x`) and PowerShell 7+ (`.NET 6/8+`).

---

## Decision

1. **Use Official Windows Power Management APIs:**
   - Call `kernel32.dll!SetThreadExecutionState` once with `ES_CONTINUOUS | ES_SYSTEM_REQUIRED` (and optionally `ES_DISPLAY_REQUIRED`) on entry, and attempt to restore the prior state in a `finally` block. Retry and pending recovery follow [ADR-002](ADR-002-thread-local-lock-stacks.md).
   - Call `powrprof.dll!CallNtPowerInformation` (`SystemExecutionState = 16`) for unprivileged OS-wide wake inspection in `Get-AwakeStatus`.
2. **Compile Inline C# Lazily (`Initialize-AwakeInterop`):**
   - Keep the C# P/Invoke definition inline inside `PSAwake.psm1` and compile via `Add-Type` only when a non-`-WhatIf` power operation or status query executes.
3. **Wrap Native Calls in PowerShell Mock Seams:**
   - Expose `Invoke-Win32SetExecutionState` and `Invoke-Win32GetSystemExecutionState` as private PowerShell functions so Pester tests can intercept all Win32 traffic without touching host OS power state.

---

## Consequences

- **Positive:** Zero synthetic HID side effects, zero polling spam, zero external binary dependencies, full source auditability, and unprivileged execution on both PowerShell 5.1 and 7+.
- **Positive:** `-WhatIf` dry runs validate inputs and labels without incurring `Add-Type` compilation overhead or failing on non-Windows inspection hosts until interop is actually invoked.
- **Limitation:** `SetThreadExecutionState` prevents idle sleep timers only; corporate GPO HID inactivity lock screens (`Interactive logon: Machine inactivity limit`) and hardware lid-close sleep remain governed by Windows policy (documented in [Troubleshooting](../../operations/troubleshooting.md)).
