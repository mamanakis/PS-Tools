# PSAwake — User Guide & Command Reference

This guide describes PSAwake at this source revision. For a released version, use the guide at its release tag. `Start-Awake -ProcessId` and `-AllowDisplayOffWhileLocked` were introduced in v2.5.0.

- For installation, offline deployment, `AllSigned` signing, and `$PROFILE` setup, see [Installation & Deployment](installation-and-deployment.md).
- For operational caveats and error resolution, see [Troubleshooting](troubleshooting.md).

---

## 1. Command Reference

### 1.1 `Start-Awake` (Alias: `awake`)

Keeps Windows awake indefinitely, for a fixed duration, until a target timestamp, or while an existing local process runs.

| Parameter | Type | Default | Parameter Set | Description |
|---|---|---|---|---|
| `-Hours` | `int` | `0` | `Duration` | Hours to stay awake. |
| `-Minutes` | `int` (Pos 0) | `0` | `Duration` | Minutes to stay awake. The `-TimeLimit` alias also takes **minutes**, unlike PowerToys `--time-limit` (seconds). If all three duration values are `0`, runs until canceled (`Ctrl+C` foreground, `Stop-Awake` background). |
| `-Seconds` | `int` | `0` | `Duration` | Seconds to stay awake. |
| `-Until` | `string` (Mandatory) | — | `Until` | Target time-only string (`17:00`, `5:30 PM`, rolls to tomorrow if past) or full timestamp (`2027-01-15 08:00`, `2026-12-14T02:00:00Z`, throws if in the past). |
| `-ProcessId` | `int` (Mandatory) | — | Process | Hold a request until the specified local process exits. Cannot be combined with duration or `-Until`; cannot target the current PowerShell host. |
| `-DisplayOn` (`-d`) | `switch` | `false` | All | Also requests that Windows keep the display on (`ES_DISPLAY_REQUIRED`). |
| `-AllowDisplayOffWhileLocked` | `switch` | `false` | All | Requires `-DisplayOn`. Allows the current Windows session’s display to turn off while locked without releasing the system request. |
| `-Background` | `switch` | `false` | All | Return a detached request object after acquisition; survives normal terminal closure. |
| `-Name` | `string` | Auto | All | Friendly label for request status. |
| `-NoProgress` | `switch` | `false` | All | Disables the `Write-Progress` countdown bar during timed runs. |
| `-Quiet` | `switch` | `false` | All | Suppresses Stream 6 (`Write-Information`) status messages. |
| `-WhatIf` | `switch` | `false` | All | Previews the request without acquiring it or loading Win32 interop. |
| `-Confirm` | `switch` | `false` | All | Prompts before acquiring the request. Accepting starts the real run. |

```powershell
# Keep system awake indefinitely (monitor can still sleep) until Ctrl+C
awake

# Keep both system and display awake for 90 minutes with a live countdown bar
awake 90 -DisplayOn

# Keep awake until 5:00 PM local time (rolls over to tomorrow if 17:00 already passed today)
awake -Until '17:00' -d

# Keep awake until an explicit future timestamp (local or ISO-8601 UTC/offset)
Start-Awake -Until '2027-01-15 08:00' -DisplayOn

# Keep the system awake for two hours; let the display turn off while locked
Start-Awake -Hours 2 -DisplayOn -AllowDisplayOffWhileLocked

# Keep the system awake while an already-running local process runs
Start-Awake -ProcessId 1234
```

Fixed durations use elapsed time starting at acquisition; `-Until` instead tracks the specified wall-clock instant. `TargetEndTime` for a fixed duration is an estimate made at acquisition, while `Remaining` uses the elapsed timer.

A full timestamp must include a date and a clock time. Use an ISO-style timestamp (use `Z` or a numeric offset when specifying an explicit offset) or a standard full local date/time in your culture. A date alone or a time plus offset without a date is rejected.

When the local clock repeats an hour, a time-only `-Until` selects the first occurrence still in the future. A full local timestamp in the repeated hour uses standard time; specify an ISO 8601 offset to select the other occurrence. Banners display the local UTC offset at the deadline, not the offset at launch.

Lock awareness is opt-in for `Start-Awake` only. It checks the current Windows session about once a second. Locking drops only this invocation’s display request, and unlocking restores it only while the invocation remains active. It does not force the monitor off, reset or pause a timer, change Windows lock policy, or override display requests held by an outer invocation or another application. If the initial lock state is unknown, the normal `-DisplayOn` behavior applies until a valid state is read; transient query failures retain the last known state.

Process binding requests only permission to wait for the target. The command does not start, stop, or follow children of that process. A missing, inaccessible, or already-exited target does not acquire a wake request. `Ctrl+C` requests cleanup without stopping the target; see [pending restoration](troubleshooting.md#3-common-error-reference-fullyqualifiederrorid) if cleanup fails. The target is resolved only for a real run, not for `-WhatIf`.

---

### 1.2 `Invoke-WithAwake` (Alias: `iawake`)

Holds a wake lock while a `ScriptBlock` or validated script/executable runs, or while tracking a Windows shell launch. A `finally` block attempts to restore the prior state and retries once if Windows reports failure. If both attempts fail, PSAwake reports `RestoreExecutionStateFailed` without masking an original workload error. A restoration message confirms cleanup, not workload success. See [Troubleshooting](troubleshooting.md#3-common-error-reference-fullyqualifiederrorid).

| Parameter | Type | Default | Parameter Set | Description |
|---|---|---|---|---|
| `-ScriptBlock` | `scriptblock` (Pos 0, Mandatory) | — | `ScriptBlock` | Inline PowerShell workload to execute. |
| `-FilePath` | `string` (Mandatory) | — | `FilePath` | Literal path to an existing `.ps1`, `.cmd`, `.bat`, `.exe`, or `.com` file. |
| `-LaunchTarget` | `string` (Mandatory) | — | `LaunchTarget` | Existing literal `.lnk`, `.url`, `.appref-ms`, `.exe`, or absolute non-file URI. |
| `-LaunchArguments` | `string` | Empty | `LaunchTarget` | Native argument string for `.exe` only; passed without splitting. |
| `-ProcessNameRegex` | `string` | None | `LaunchTarget` | Case-insensitive, culture-invariant regex over process names without `.exe`; 50 ms timeout per match. |
| `-ReuseExistingProcess` | `switch` | `false` | `LaunchTarget` | With a process-name regex, fall back to a single same-session baseline process when no viable new match remains. |
| `-Background` | `switch` | `false` | `LaunchTarget` | Detach the wait and return a request object; requires `-PickerMode Never`. |
| `-StartupTimeoutSeconds` | `int` | `15` | `LaunchTarget` | Discovery window after activation, 1–120 seconds. |
| `-PollIntervalMilliseconds` | `int` | `750` | `LaunchTarget` | Discovery interval, 250–2,000 ms. |
| `-PickerMode` | `string` | `Never` | `LaunchTarget` | `Never` disables the picker, `Auto` offers it on unresolved attribution in a supported console, `Always` requires a supported console and always offers the picker. |
| `-Name` | `string` | Auto | All | Label for status, messages, and `-WhatIf`. Defaults to the leaf filename for `-FilePath` or a generic script or launch label; PSAwake does not echo script-block source or the URI in its own messages. |
| `-ArgumentList` | `object[]` | `@()` | `ScriptBlock`, `FilePath` | Positional arguments passed to the script block or file. |
| `-DisplayOn` (`-d`) | `switch` | `false` | All | Also prevents the monitor from turning off. |
| `-Quiet` | `switch` | `false` | All | Suppresses Stream 6 (`Write-Information`) status messages. |
| `-WhatIf` | `switch` | `false` | All | Validates inputs and displays the label without acquiring the wake request or running the workload. |
| `-Confirm` | `switch` | `false` | All | Prompts using the label after input validation. Accepting acquires the request and runs the workload. |

```powershell
# In a PSAwake source checkout, keep the system awake during local validation
iawake { .\Invoke-Build.ps1 -SkipPackage }

# Preview a read-only workload without running it or changing power state
Invoke-WithAwake -Name 'File inventory' -DisplayOn -WhatIf {
    Get-ChildItem -LiteralPath . -File
}

# Preview a validated script file without running it
iawake -FilePath .\Invoke-Build.ps1 -WhatIf
```

---

### 1.3 `Get-AwakeStatus` (Aliases: `awakestatus`, `gawake`)

Reports active session locks on the calling thread alongside unprivileged OS-wide wake flags from `powrprof.dll`.

| Parameter | Type | Default | Description |
|---|---|---|---|
| `-Quiet` (`-q`) | `switch` | `false` | Returns `[bool]` (`$true` if this thread has a tracked wake-lock frame, including pending restoration, `$false` otherwise) without querying Windows-wide flags. |
| `-Requests` | `switch` | `false` | Lists `PSAwake.Request` rows in the current user/Windows session. Cannot be combined with `-Quiet`. |

#### Key `PSAwake.Status` Properties & ETS Shortcuts

| Property / Alias | Type | Example | Purpose |
|---|---|---|---|
| `IsSessionActive` (`Active`) | `bool` | `True` | Whether this PowerShell thread has a tracked frame, including pending restoration. |
| `SessionMode` (`Mode`) | `string` | `System + Display` | `Inactive`, `SystemOnly`, `System + Display`, or `Restore pending` if Windows did not confirm cleanup. |
| `NestingDepth` (`Depth`) | `int` | `2` | Active depth of nested `Invoke-WithAwake` calls on this thread. |
| `RemainingFormatted` | `string` | `1d 02:00:00` | `-` when inactive, `Indefinite` when active without a timed deadline (including a process-bound request), or a formatted countdown. |
| `Elapsed` | `timespan?` | `00:14:22` | Monotonic elapsed time for the top-most lock, sampled with `Remaining`. Query again for refreshed values. |
| `IsAnyAwake` | `bool` | `True` | `$true` if this thread is active or Windows reports a system or display request. |
| `OSAwayMode` | `bool?` | `$null` | Retained for compatibility; the documented Windows status query does not provide an away-mode value. |
| `PromptBadge` | `string` | `[AWAKE+DISP]` | Ready-to-render prompt tag (`[AWAKE]`, `[AWAKE+DISP]`, `[OS:AWAKE]`, `[OS:AWAKE+DISP]`, or empty). |
| `Summary` (`PropertySet`) | `PropertySet` | `awakestatus \| Select-Object Summary` | Projects the 7 compact summary fields. |

```powershell
# Compact 7-column status table (default view)
awakestatus

# Full 13-property list view
awakestatus | Format-List

# Project the built-in Summary PropertySet
awakestatus | Select-Object -Property Summary

# Boolean check across both this session and external OS processes
if ((awakestatus).IsAnyAwake) {
    Write-Output 'An active session or OS wake request is present.'
}
```

---

### 1.4 `Export-AwakeAgentSkills`

Cleanup uses a path-bound checksum footer added at export. Edited, moved, copied, and older unmarked files are left in place. When upgrading, use `-Clean -WhatIf` to preview owned files and review older unmarked exports manually. Do not expect `-Clean` to remove directory trees or automatically adopt pre-2.4 exports. Linked paths are not traversed.

Exports AI agent configuration files (`AGENTS.md`, `CLAUDE.md`, and `.agents/skills/keep-alive/SKILL.md`) with UTF-8 (no BOM) and LF line endings. Use an explicit target path: the checkout wrappers default to the repository root, while the module function defaults to the module directory. Review edits before using `-Force`.

| Parameter | Type | Default | Description |
|---|---|---|---|
| `-Path` | `string` | Module root | Target directory where agent files are written or cleaned. |
| `-Clean` | `switch` | `false` | Removes only unchanged files created by PSAwake at the original path. Never removes directories. |
| `-Force` | `switch` | `false` | Overwrites existing regular agent files during export. Does not claim an unowned file or override cleanup safeguards. |
| `-PassThru` | `switch` | `false` | Returns a `PSAwake.AgentSkillsExport` summary object. |
| `-WhatIf` / `-Confirm` | `switch` | `false` | Previews or confirms file creation, overwrite, or removal. |

```powershell
$workspace = '..\awake-workspace' # Replace with your intended workspace.

# Export via the module function or either checkout wrapper
Export-AwakeAgentSkills -Path $workspace -PassThru
.\PSAwake.ps1 -ExportAgentSkills -Path $workspace
.\Export-AwakeAgentSkills.ps1 -Path $workspace

# Preview removal of unchanged PSAwake exports; omit -WhatIf to apply it.
.\PSAwake.ps1 -ExportAgentSkills -Path $workspace -Clean -WhatIf
```

---

### 1.5 `Stop-Awake`

Cancel one background request from the current Windows user and session. Pass its `Id` (including by pipeline property name), or use `-Select` interactively and press Enter to cancel the selection. `-WhatIf` previews without sending cancellation; `-Confirm` asks before sending it. `Stop-Awake` does not close the tracked process or release another request, even when both watch the same PID. Foreground requests are stopped with `Ctrl+C` in their owning console.

---

## 2. Common Recipes & Patterns

### 2.1 Clean Pipeline Output & Stream 6 Logging

`PSAwake` writes status banners exclusively to **Stream 6 (`Information`)**, never Stream 1 (`Success`).

- **Suppress banners in data pipelines:**
  ```powershell
  iawake -Quiet { Get-ChildItem .\logs -Recurse } | Export-Csv .\out.csv -NoTypeInformation
  ```
- **Redirect banners to a log file while keeping stdout clean:**
  ```powershell
  iawake -Name 'Export' { .\export.ps1 } 6>> .\awake.log
  ```

### 2.2 Nested Workloads Without Downgrading Display Locks

An outer `-DisplayOn` lock is automatically preserved when an inner helper calls `Invoke-WithAwake` without `-DisplayOn`:

1. Outer `Invoke-WithAwake -DisplayOn -Name 'Release Pipeline'` acquires `System + Display` (`Depth = 1`).
2. Inner `Invoke-WithAwake -Name 'Compile Step'` merges flags via bitwise OR (`System + Display`, `Depth = 2`).
3. When the inner step finishes, `Depth` returns to `1` and `System + Display` remains active until the outer block exits.

### 2.3 Wrapping Detached GUI Installers

If an executable spawns a child GUI process and exits immediately, the wake lock would release early. Force synchronous waiting with `Start-Process -Wait`:

```powershell
iawake -Name 'Vendor Setup' -DisplayOn {
    Start-Process -FilePath .\installer.exe -ArgumentList '/S' -Wait
}
```

#### Tracking a shortcut, URI, or detached launcher

```powershell
# Track the Windows App worker on the local PC
iawake -LaunchTarget '.\Cloud PC.lnk' -ProcessNameRegex '^msrdc$' -PickerMode Auto

# Pass the complete, unchanged protocol URI from a variable
iawake -LaunchTarget $cloudPcUri -ProcessNameRegex '^msrdc$' -PickerMode Auto

# Track a detached worker from a vendor setup program
iawake -LaunchTarget '.\setup.exe' -LaunchArguments '/S' -ProcessNameRegex '^vendorworker$'
```

PSAwake does not request elevation; targets that require elevation are outside this workflow. The Windows shell may return before the worker starts, so PSAwake holds the request through discovery. By default, automatic discovery selects only a single live new regex match. With `-ReuseExistingProcess` and an explicit regex, it may select a single surviving baseline match when no viable new match remains. Both must be in the calling Windows session. A name match is a heuristic, not proof of attribution. For ambiguous foreground launches, use `-PickerMode Always` to select distinguishable workers. Increase the startup timeout for a slow sign-in.

The picker offers new or existing processes (both honor the regex), rescan without relaunching, or cancel. It accepts multiple rows via `Out-GridView` when available, otherwise via comma-separated console row numbers. Metadata can be blank; command lines are not collected. `Auto` and `Always` need an interactive PowerShell console without redirected standard streams. For scripts and jobs, use `Never` (the default); unresolved attribution produces a terminating error after launch. Cancel or press `Ctrl+C` in a foreground wait to release the request without closing the app. Foreground launch mode emits no workload objects or exit code; background launch returns a request object.

For Windows App, `msrdc` is a useful candidate, not a guarantee: one process may survive disconnect, be reused, or represent more than one connection. Do not track both the Windows App hub and the Remote Desktop worker if you need the request to end when the worker exits. Run the command on the local PC; running inside Azure Virtual Desktop or the Cloud PC affects only that host's idle power request and never overrides Remote Desktop session policies.

### 2.4 Run two Windows App desktops and keep Awake after closing PowerShell

`-ReuseExistingProcess`, `-Background`, `Get-AwakeStatus -Requests`, and `Stop-Awake` were introduced in v2.7.0.

Put each script next to its corresponding shortcut on the **local Windows PC**. Each script launches its own desktop and creates its own request. They can run in either order or at nearly the same time. Omit `-Background` to wait in that terminal, or supply it to run both scripts from one terminal and close it after both commands return.

`Start-FinanceVdi.ps1`:

```powershell
param([switch]$Background)
Invoke-WithAwake -LaunchTarget (Join-Path $PSScriptRoot 'Finance VDI.lnk') `
    -Name 'Finance VDI' -ProcessNameRegex '^msrdc$' -ReuseExistingProcess -Background:$Background
```

`Start-EngineeringVdi.ps1`:

```powershell
param([switch]$Background)
Invoke-WithAwake -LaunchTarget (Join-Path $PSScriptRoot 'Engineering VDI.lnk') `
    -Name 'Engineering VDI' -ProcessNameRegex '^msrdc$' -ReuseExistingProcess -Background:$Background
```

```powershell
$finance = .\Start-FinanceVdi.ps1 -Background
$engineering = .\Start-EngineeringVdi.ps1 -Background
Get-AwakeStatus -Requests
Stop-Awake -Id $finance.Id -WhatIf
Stop-Awake -Id $finance.Id

# From another terminal, use the same module version and your Windows account/session:
Get-AwakeStatus -Requests
Stop-Awake -Select

# Background Awake also works without a launch target:
$timer = awake 90 -DisplayOn -Background -Name 'Focus time'
```

Without `-Background`, the console prints each matched name and PID after attachment (Stream 6; use `-Quiet` to suppress it). Background startup instead returns one `PSAwake.Request` object with `Id`, `Processes`, display state, and timing. `Get-AwakeStatus -Requests` lists published process-bound foreground and background requests for the current Windows user and session. Its `WaitingOn` column shows the names and PIDs; for the full, untruncated list use `(Get-AwakeStatus -Requests).Processes`. The regular status object and `-Quiet` behavior are unchanged.

Automatic selection of an existing match requires `-ReuseExistingProcess` and an explicit regex; foreground picker selection remains available. A unique viable new worker still takes priority; ambiguous matches are not guessed. Concurrent reuse-enabled calls serialize **launch and discovery**, not the wait. Two requests can show the same PID. Stop a detached request by ID or interrupt its foreground owner without terminating the shared process or releasing another request. A shared process cannot tell Awake which desktop closed. If the client remains running after disconnect, the requests remain active until the process exits or you stop them. Stop foreground waits with `Ctrl+C`.

`-Background` survives normal terminal closure after startup, not Windows logoff, restart, or host policies that terminate child processes. This is not a service or a scheduled task. It uses the currently running PowerShell edition and respects normal execution policy; the worker script must also be allowed or signed as applicable. `Invoke-WithAwake -Background` is for `-LaunchTarget` and uses `-PickerMode Never`. `-ScriptBlock` and `-FilePath` retain foreground pipeline and exit-code behavior.

### 2.5 Interactive Tab Completion & Built-In Help

- Press `Tab` after `awake -Minutes `, `awake -Hours `, `awake -Until `, or `iawake -FilePath ` for dynamic completions (common durations, upcoming clock boundaries, and filtered script/executable files).
- Access built-in conceptual and cmdlet help offline at any time:
  ```powershell
  Get-Help about_PSAwake
  Get-Help Start-Awake -Full
  Get-Help Invoke-WithAwake -Full
  Get-Help Get-AwakeStatus -Full
  ```
