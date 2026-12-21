# PSAwake — User Guide & Command Reference

This guide covers every exported cmdlet, parameter, Extended Type System (ETS) property, and common pipeline/automation pattern in **PSAwake v2.4.0**.

- For installation, offline deployment, `AllSigned` signing, and `$PROFILE` setup, see [Installation & Deployment](installation-and-deployment.md).
- For operational caveats and error resolution, see [Troubleshooting](troubleshooting.md).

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
| `-DisplayOn` (`-d`) | `switch` | `false` | All | Also prevents the monitor from turning off (`ES_DISPLAY_REQUIRED`). |
| `-NoProgress` | `switch` | `false` | All | Disables the `Write-Progress` countdown bar during timed runs. |
| `-Quiet` | `switch` | `false` | All | Suppresses Stream 6 (`Write-Information`) status messages. |
| `-WhatIf` / `-Confirm` | `switch` | `false` | All | Dry-run / confirmation without loading Win32 interop or changing power state. |

```powershell
# Keep system awake indefinitely (monitor can still sleep) until Ctrl+C
awake

# Keep both system and display awake for 90 minutes with a live countdown bar
awake 90 -DisplayOn

# Keep awake until 5:00 PM local time (rolls over to tomorrow if 17:00 already passed today)
awake -Until '17:00' -d

# Keep awake until an explicit future timestamp (local or ISO-8601 UTC/offset)
Start-Awake -Until '2027-01-15 08:00' -DisplayOn
```

---

### 1.2 `Invoke-WithAwake` (Alias: `iawake`)

Holds a wake lock only for the lifetime of a `ScriptBlock` or validated script/executable file, then restores the exact prior power state in a `finally` block.

| Parameter | Type | Default | Parameter Set | Description |
|---|---|---|---|---|
| `-ScriptBlock` | `scriptblock` (Pos 0, Mandatory) | — | `ScriptBlock` | Inline PowerShell workload to execute. |
| `-FilePath` | `string` (Mandatory) | — | `FilePath` | Literal path to an existing `.ps1`, `.cmd`, `.bat`, `.exe`, or `.com` file. |
| `-Name` | `string` | Auto | All | Safe human-readable label for logs and `-WhatIf` (prevents raw `ScriptBlock` secrets from appearing in transcripts). |
| `-ArgumentList` | `object[]` | `@()` | All | Positional arguments passed to the `ScriptBlock` or executable. |
| `-DisplayOn` (`-d`) | `switch` | `false` | All | Also prevents the monitor from turning off. |
| `-Quiet` | `switch` | `false` | All | Suppresses Stream 6 (`Write-Information`) status messages. |
| `-WhatIf` / `-Confirm` | `switch` | `false` | All | Validates inputs and displays the safe label without running the workload. |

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
| `-Quiet` (`-q`) | `switch` | `false` | Returns `[bool]` (`$true` if the current session/thread holds a wake lock, `$false` otherwise) instead of a `PSAwake.Status` object. |

#### Key `PSAwake.Status` Properties & ETS Shortcuts

| Property / Alias | Type | Example | Purpose |
|---|---|---|---|
| `IsSessionActive` (`Active`) | `bool` | `True` | Whether this PowerShell thread holds an active lock. |
| `SessionMode` (`Mode`) | `string` | `System + Display` | `Inactive`, `SystemOnly`, or `System + Display`. |
| `NestingDepth` (`Depth`) | `int` | `2` | Active depth of nested `Invoke-WithAwake` calls on this thread. |
| `RemainingFormatted` | `string` | `1d 02:00:00` | `-`, `Indefinite`, or multi-day `Xd hh:mm:ss` countdown. |
| `Elapsed` | `timespan?` | `00:14:22` | Elapsed runtime of the top-most session lock. |
| `IsAnyAwake` | `bool` | `True` | `$true` if either this session *or* any other Windows process holds a wake request. |
| `PromptBadge` | `string` | `[AWAKE+DISP]` | Ready-to-render prompt tag (`[AWAKE]`, `[AWAKE+DISP]`, `[OS:AWAKE]`, `[OS:AWAKE+DISP]`, or empty). |
| `Summary` (`PropertySet`) | `PropertySet` | `awakestatus \| Select-Object Summary` | Projects the 7 compact summary fields. |

```powershell
# Compact 7-column status table (default view)
awakestatus

# Full 12-property list view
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

Exports AI agent configuration files (`AGENTS.md`, `CLAUDE.md`, and `.agents/skills/keep-alive/SKILL.md`) with UTF-8 (no BOM) and LF line endings.

| Parameter | Type | Default | Description |
|---|---|---|---|
| `-Path` | `string` | Module root | Target directory where agent files are written or cleaned. |
| `-Clean` | `switch` | `false` | Removes only unchanged files created by PSAwake at the original path. Never removes directories. |
| `-Force` | `switch` | `false` | Overwrites existing regular agent files during export. Does not claim an unowned file or override cleanup safeguards. |
| `-PassThru` | `switch` | `false` | Returns a `PSAwake.AgentSkillsExport` summary object. |
| `-WhatIf` / `-Confirm` | `switch` | `false` | Previews or confirms file creation, overwrite, or removal. |

```powershell
# Export via module cmdlet
Export-AwakeAgentSkills -Path . -Force -PassThru

# Export via primary CLI wrapper or stand-alone script
.\PSAwake.ps1 -ExportAgentSkills
.\Export-AwakeAgentSkills.ps1 -Force -PassThru

# Preview cleanup of unchanged PSAwake exports
.\PSAwake.ps1 -ExportAgentSkills -Clean -WhatIf

# Clean unchanged PSAwake exports
.\PSAwake.ps1 -ExportAgentSkills -Clean
```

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

### 2.4 Interactive Tab Completion & Built-In Help

- Press `Tab` after `awake -Minutes `, `awake -Hours `, `awake -Until `, or `iawake -FilePath ` for dynamic completions (common durations, upcoming clock boundaries, and filtered script/executable files).
- Access built-in conceptual and cmdlet help offline at any time:
  ```powershell
  Get-Help about_PSAwake
  Get-Help Start-Awake -Full
  Get-Help Invoke-WithAwake -Full
  Get-Help Get-AwakeStatus -Full
  ```
