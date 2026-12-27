# PSAwake — Troubleshooting & Operational Caveats

This runbook explains Windows Power Management boundaries, common error identifiers, and diagnostic steps when operating **PSAwake**.

---

## 1. Windows Power Policy & Hardware Boundaries

| Symptom | Root Cause | Resolution / Expected Behavior |
|---|---|---|
| **Corporate PC still shows the Windows lock screen after 10–15 minutes** | Domain/STIG Group Policy (`Interactive logon: Machine inactivity limit`) monitors physical HID (keyboard/mouse) input separately from `SetThreadExecutionState`. | **Expected Windows security boundary.** By design, `PSAwake` never injects fake keystrokes (`SendKeys`) to bypass security policies. Even when the lock screen engages, Windows keeps the underlying session awake and your background build, backup, or script continues running uninterrupted. |
| **Laptop sleeps when closing the lid or pressing the power button** | `SetThreadExecutionState` inhibits *idle* sleep and display timers only; it does not override explicit hardware actions or manual sleep commands. | If clamshell operation is required, configure *"Choose what closing the lid does"* to **Do nothing** (on AC power) in Windows Power Options. |
| **Laptop hibernates on critical battery** | Windows Critical Battery Action overrides thread execution requests to prevent data loss. | Connect AC power during long unattended workloads. |
| **Idle-triggered maintenance does not run while `-DisplayOn` is active** | Windows Task Scheduler can treat an active display request as non-idle. | Use system-only mode unless the display is needed. An opt-in lock-aware request may release its own display flag while locked, but other applications can still keep it active. |
| **Display state does not change on lock/unlock with `-AllowDisplayOffWhileLocked`** | `WTSQuerySessionInformationW` failed or returned a malformed response (for example, in a non-standard, Citrix, VMware, or nested RDP session), so `Start-Awake` kept the last known state. | Re-run `Start-Awake -DisplayOn -AllowDisplayOffWhileLocked` with `-Verbose` or `-Debug` to inspect the failure reason, buffer size, and Win32 error code. |
| **Wake lock releases immediately when running an installer `.exe`** | Many GUI setup bootstrappers spawn a detached child process and exit the parent launcher immediately. | Wrap the launcher with `Start-Process -Wait` inside `Invoke-WithAwake`:<br>`iawake -DisplayOn { Start-Process .\setup.exe -Wait }` |

---

## 2. Verifying OS-Level Wake Requests

### Inside PowerShell (Unprivileged)
Run `Get-AwakeStatus` (`awakestatus`) in the same session or another terminal:

```powershell
# Inspect current session + OS-wide flags
Get-AwakeStatus | Format-List

# Check whether any process on the system is holding a wake request
(Get-AwakeStatus).IsAnyAwake
```

- `IsSessionActive` reflects the calling PowerShell thread's lock stack. `-Quiet` inspects only this stack and does not query Windows.
- `OSSystemRequired` and `OSDisplayRequired` query `powrprof.dll!CallNtPowerInformation` across **all** running processes and terminals without requiring Administrator rights.

### Using Windows `powercfg` (Elevated Administrator Prompt)
To inspect the exact process executable and kernel caller holding wake locks across Windows, open an **Administrator** terminal while `Start-Awake` or `Invoke-WithAwake` is active and run:

```cmd
powercfg /requests
```

Look for your `pwsh.exe` or `powershell.exe` under `SYSTEM:` and under `DISPLAY:` while its display request is active. With `-AllowDisplayOffWhileLocked`, that display request can be absent while locked. Request flags are not proof that Windows will ignore manual sleep, battery limits, or device policy.

---

### Brokered launches and Remote Desktop

Run `iawake -LaunchTarget` on the machine whose idle sleep you want to defer. For a Windows App shortcut, try `-ProcessNameRegex '^msrdc$' -PickerMode Auto`. If no new worker appears, increase `-StartupTimeoutSeconds`, rescan, or explicitly choose an existing same-session process. A stale selection is revalidated rather than followed by PID alone. To allow a unique existing client match without a picker, supply `-ReuseExistingProcess` with the regex. If the connection ends but the client remains, use `Ctrl+C` for foreground tracking or `Get-AwakeStatus -Requests` and `Stop-Awake -Id` for a detached request. PSAwake does not detect protocol state. See the [launch guide](user-guide.md#tracking-a-shortcut-uri-or-detached-launcher).

### Background startup failures

If the detached worker exits before readiness, check that `PSAwake.Worker.ps1` is installed beside the manifest and allowed by the normal script execution policy. If startup reports a worker error in parentheses (for example, `AwakeWorkerFailed`), it is part of the startup message, not a `FullyQualifiedErrorId` from the parent command. For a launch, check whether the application opened before retrying; a foreground invocation can provide more detail.

## 3. Common Error Reference (`FullyQualifiedErrorId`)

`RestoreExecutionStateFailed` means the same-thread restore did not succeed after two attempts. `Get-AwakeStatus` on that thread reports `Restore pending` for tracked, unresolved cleanup. A subsequent awake invocation on the same thread retries pending restoration before acquiring a new request. If the request persists, close that PowerShell host.

| Error ID | Cause | How to Fix |
|---|---|---|
| `PastUntilTimestamp` | A full date/time or ISO-8601 `-Until` value (e.g., `'2026-01-01 17:00'` or `'2026-12-14T00:30:00Z'`) is in the past. Full timestamps never auto-roll to tomorrow. | Supply a future date/time, or pass a time-only string (e.g., `awake -Until '17:00'`) if you want automatic next-day rollover. |
| `InvalidDstUntilTime` | Requested local `-Until` clock time falls inside a non-existent Daylight Saving Time spring-forward gap on the selected date. An already elapsed gap rolls forward for time-only input, not for a dated timestamp. | Choose a valid local wall-clock time (such as `'03:00'`) or pass an unambiguous ISO-8601 UTC/offset timestamp (`'2026-03-08T09:30:00Z'`). |
| `InvalidUntilFormat` | `-Until` string could not be parsed, contained an invalid calendar date (e.g., `2026-02-29`), or used an out-of-range clock (`25:00`, `13:30 PM`). | Use `HH:mm`, `HH:mm:ss`, `h:mm tt`, `yyyy-MM-dd HH:mm[:ss]`, or ISO-8601 (`yyyy-MM-ddTHH:mm:ssZ` / `±HH:mm`). |
| `PlatformNotSupported` | Command was invoked on Linux or macOS (`$env:OS -ne 'Windows_NT'`). | `PSAwake` targets Windows Win32 APIs; on macOS use built-in `caffeinate`, and on Linux use `systemd-inhibit`. |
| `AwakePathNotFile` / `AwakePathIsDirectory` | `-FilePath` resolved to a non-filesystem item or directory. | Supply a literal path to an existing file. |
| `AwakeInvalidLaunchTarget` | Target is not a supported literal file or non-file absolute URI. | Use a supported file or pass the complete protocol URI. |
| `AwakeInvalidLaunchArguments` | Launch arguments supplied for a shortcut or URI. | Pass arguments only for a `.exe` target. |
| `AwakeInvalidProcessNameRegex` | Invalid process-name regex. | Correct the pattern before retrying. |
| `AwakeProcessNameRegexTimeout` | Process-name regex exceeds 50 ms per match. | Use a simpler, anchored expression. |
| `AwakeShellLaunchFailed` | Windows could not open the target. | Check the shortcut, protocol association, and application policy. |
| `AwakeLaunchRequiresUserSession` | No local Windows user session. | Run in a local Windows user session. |
| `AwakeLaunchPickerUnavailable` | Always was requested without a supported interactive console. | Use an interactive console or specify `Never`. |
| `AwakeLaunchUnresolved` | No unique eligible match, or the selected identity could not be opened, and no picker is available. | Use a precise regex or the picker. The application may already be open. |
| `AwakeReuseRequiresRegex` | `-ReuseExistingProcess` was supplied without `-ProcessNameRegex`. | Supply a precise process-name regex. |
| `AwakeBackgroundRequiresNoPicker` | A background launch requested an interactive picker. | Leave `-PickerMode` at `Never`, or perform the selection in a foreground launch. |
| `AwakeLaunchBusy` | Another reuse-enabled launch did not complete discovery before the caller's gate timeout. | Let the other launch resolve and retry. This request did not open the target. |
| `AwakeBackgroundRequestNotFound` | No active background request with that ID is visible to this user in the current Windows session. | Refresh `Get-AwakeStatus -Requests` and verify the ID. |
| `AwakeStopPending` | Cancellation was sent, but the worker did not exit within the confirmation timeout. | Refresh `Get-AwakeStatus -Requests`. Do not terminate the watched client to stop Awake. |
| `UnsupportedFileExtension` (`Invoke-WithAwake -FilePath`) | `-FilePath` pointed to an unsupported file (e.g., `.txt`, `.md`). | Pass an existing `.ps1`, `.cmd`, `.bat`, `.exe`, or `.com` file, or invoke arbitrary PowerShell commands inside a `{ ScriptBlock }`. |

---

## Related Documents

- [User Guide & Command Reference](user-guide.md)
- [Installation & Deployment Guide](installation-and-deployment.md)
- [Support (`SUPPORT.md`)](../../SUPPORT.md)
