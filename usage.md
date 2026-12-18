# PSAwake — Complete User & Operations Guide

This guide covers every cmdlet parameter, installer switch, stream/piping pattern, enterprise deployment workflow, and troubleshooting scenario for **PSAwake v2.2.0**.

---

## 1. Command Reference

### 1.1 `Start-Awake` (Alias: `awake`)

Keeps Windows awake indefinitely, for a fixed duration, or until a target timestamp.

| Parameter | Type | Default | Parameter Set | Description |
|---|---|---|---|---|
| `-Hours` | `int` | `0` | `Duration` | Hours to stay awake. |
| `-Minutes` | `int` (Pos 0) | `0` | `Duration` | Minutes to stay awake. If `Hours`, `Minutes`, and `Seconds` are all `0`, runs indefinitely until `Ctrl+C`. |
| `-Seconds` | `int` | `0` | `Duration` | Seconds to stay awake. |
| `-Until` | `string` (Mandatory) | — | `Until` | Target time-only string (`17:00`, `5:30 PM`, rolls to tomorrow if past) or full timestamp (`2027-01-15 08:00`, `2026-12-14T02:00:00Z`, throws if in the past). |
| `-DisplayOn` (`-d`) | `switch` | `false` | All | Also prevents the monitor from turning off. |
| `-NoProgress` | `switch` | `false` | All | Disables the `Write-Progress` countdown bar. |
| `-Quiet` | `switch` | `false` | All | Suppresses Stream 6 (`Write-Information`) status messages. |
| `-WhatIf` / `-Confirm` | `switch` | `false` | All | Dry-run / confirmation without loading Win32 interop or changing power state. |

### 1.2 `Invoke-WithAwake` (Alias: `iawake`)

Holds a wake lock only for the lifetime of a `ScriptBlock` or validated file, then restores the exact prior power state in a `finally` block.

| Parameter | Type | Default | Parameter Set | Description |
|---|---|---|---|---|
| `-ScriptBlock` | `scriptblock` (Pos 0, Mandatory) | — | `ScriptBlock` | Inline PowerShell workload to execute. |
| `-FilePath` | `string` (Mandatory) | — | `FilePath` | Literal path to an existing `.ps1`, `.cmd`, `.bat`, `.exe`, or `.com` file. |
| `-Name` | `string` | Auto | All | Safe human-readable label for logs and `-WhatIf` (prevents raw `ScriptBlock` secrets from appearing in transcripts). |
| `-ArgumentList` | `object[]` | `@()` | All | Positional arguments passed to the `ScriptBlock` or executable. |
| `-DisplayOn` (`-d`) | `switch` | `false` | All | Also prevents the monitor from turning off. |
| `-Quiet` | `switch` | `false` | All | Suppresses Stream 6 (`Write-Information`) status messages. |
| `-WhatIf` / `-Confirm` | `switch` | `false` | All | Validates inputs and displays the safe label without running the workload. |

### 1.3 `Get-AwakeStatus` (Aliases: `awakestatus`, `gawake`)

Reports active session locks and unprivileged OS-wide wake flags from `powrprof.dll`.

| Parameter | Type | Default | Description |
|---|---|---|---|
| `-Quiet` (`-q`) | `switch` | `false` | Returns `[bool]` (`$true` if the current session holds a wake lock, `$false` otherwise) instead of a `PSAwake.Status` object. |

#### Key `PSAwake.Status` Properties & Shortcuts

| Property / Alias | Type | Example | Purpose |
|---|---|---|---|
| `IsSessionActive` (`Active`) | `bool` | `True` | Whether this PowerShell session holds an active lock. |
| `SessionMode` (`Mode`) | `string` | `System + Display` | `Inactive`, `SystemOnly`, or `System + Display`. |
| `NestingDepth` (`Depth`) | `int` | `2` | Active depth of nested `Invoke-WithAwake` calls. |
| `RemainingFormatted` | `string` | `1d 02:00:00` | `-`, `Indefinite`, or multi-day `Xd hh:mm:ss` countdown. |
| `Elapsed` | `timespan?` | `00:14:22` | Elapsed runtime of the top-most session lock. |
| `IsAnyAwake` | `bool` | `True` | `$true` if either this session *or* any other Windows app holds a wake request. |
| `PromptBadge` | `string` | `[AWAKE+DISP]` | Ready-to-render prompt tag (`[AWAKE]`, `[AWAKE+DISP]`, `[OS:AWAKE]`, `[OS:AWAKE+DISP]`, or empty). |
| `Summary` (`PropertySet`) | `PropertySet` | `awakestatus \| Select-Object Summary` | Projects the 7 compact summary fields. |

---

## 2. Installer Reference (`Install-PSAwake.ps1`)

| Parameter | Values / Default | Purpose |
|---|---|---|
| `-Edition` | `'All'` (default), `'Desktop'`, `'Core'` | Installs into Windows PowerShell 5.1, PowerShell 7+, or both. |
| `-Scope` | `'CurrentUser'` (default), `'AllUsers'` | `AllUsers` installs under `Program Files` and requires an elevated Administrator session. |
| `-DocumentsRoot` | User `MyDocuments` | Overrides the root directory for sandboxed or portable installs. |
| `-AddPromptBadge` | `switch` | Idempotently inserts/updates the managed `# >>> PSAwake Prompt Indicator >>>` block in `$PROFILE` (only renders when a `PSAwake` command is active in the session). |
| `-NoImport` | `switch` | Writes and SHA-256-verifies files without importing `PSAwake` or running `Get-AwakeStatus`. |
| `-Uninstall` | `switch` | Removes module folders and strips only the managed `$PROFILE` block, preserving custom user lines. |
| `-WhatIf` | `switch` | Previews all filesystem and profile changes without modifying disk. |

---

## 3. Common Recipes & Patterns

### 3.1 Clean Pipeline Output & Stream 6 Logging

`PSAwake` writes status messages to **Stream 6 (`Information`)**, never Stream 1 (`Success`).

- **Suppress banners in pipelines:** `iawake -Quiet { Get-ChildItem .\logs -Recurse } | Export-Csv .\out.csv -NoTypeInformation`
- **Capture banners to a log file while keeping stdout clean:** `iawake -Name 'Export' { .\export.ps1 } 6>> .\awake.log`

### 3.2 Nested Workloads Without Downgrading Display Locks

An outer `-DisplayOn` lock is automatically preserved when an inner helper calls `Invoke-WithAwake` without `-DisplayOn`:

- Outer `Invoke-WithAwake -DisplayOn -Name 'Release Pipeline'` acquires `System + Display` (`Depth = 1`).
- Inner `Invoke-WithAwake -Name 'Compile Step'` merges flags via bitwise OR (`System + Display`, `Depth = 2`).
- When the inner step finishes, `Depth` returns to `1` and `System + Display` remains intact until the outer block exits.

### 3.3 Wrapping Detached GUI Installers

If an executable spawns a child process and exits immediately, the wake lock would release early. Force synchronous waiting:

- `iawake -Name 'Vendor Setup' -DisplayOn { Start-Process -FilePath .\installer.exe -ArgumentList '/S' -Wait }`

### 3.4 Enterprise `AllSigned` Deployment

In environments enforcing `Set-ExecutionPolicy AllSigned`:

1. Stage files without importing: `.\Install-PSAwake.ps1 -Edition All -NoImport`
2. Sign all four module files (`PSAwake.psd1`, `PSAwake.psm1`, `PSAwake.Types.ps1xml`, `PSAwake.Format.ps1xml`) with your internal code-signing certificate via `Set-AuthenticodeSignature`.
3. Import and verify: `Import-Module PSAwake -Force; Get-AwakeStatus`.

### 3.5 Interactive Tab Completion

Press `Tab` after `awake -Minutes `, `awake -Hours `, `awake -Until `, or `iawake -FilePath ` for dynamic suggestions (e.g., common durations, upcoming clock boundaries, and filtered executable/script files).

---

## 4. Troubleshooting & Operational Caveats

| Symptom | Cause | Resolution |
|---|---|---|
| Screen still locks after 15 minutes on a corporate PC | Group Policy (`Interactive logon: Machine inactivity limit`) tracks physical HID input independently of `SetThreadExecutionState`. | Expected Windows security behavior. Your background build/script still stays awake and running behind the lock screen. |
| Laptop sleeps when lid is closed or battery is critical | `SetThreadExecutionState` only prevents *idle* sleep timers, not hardware lid-close actions or critical-battery hibernation. | Adjust lid-close power plan settings in Windows Control Panel if clamshell operation is required. |
| Want to verify Windows sees the wake request | Need OS-level confirmation outside PowerShell. | Run `powercfg /requests` in an elevated prompt while `awake` is active; your PowerShell process will appear under `SYSTEM` (and `DISPLAY` with `-DisplayOn`). |
| `InvalidDstUntilTime` error in March | Requested local time (e.g., `02:30`) does not exist during DST spring-forward. | Specify a valid local time (e.g., `03:00`) or an explicit UTC/ISO-8601 timestamp (`2026-03-08T09:30:00Z`). |
| `PastUntilTimestamp` error | Full date/time timestamps do not roll forward to tomorrow (only time-only strings like `'17:00'` roll forward). | Provide a future date/time or use a time-only string. |
