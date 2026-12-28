# PSAwake

[![PSAwake CI](https://github.com/mamanakis/PS-Tools/actions/workflows/ci.yml/badge.svg)](https://github.com/mamanakis/PS-Tools/actions/workflows/ci.yml)
![PowerShell 5.1 | 7+](https://img.shields.io/badge/PowerShell-5.1%20%7C%207%2B-5391FE?logo=powershell&logoColor=white)
![Platform Windows](https://img.shields.io/badge/Platform-Windows-0078D6?logo=windows&logoColor=white)
![License MIT](https://img.shields.io/badge/License-MIT-green)

A PowerShell **keep-alive (`caffeinate` / PowerToys Awake alternative)** module that uses inline Win32 interop to request that Windows defer idle sleep and display timeout. Normal module use requires no external dependencies or Administrator privileges.

The module supports **Windows PowerShell 5.1 (`Desktop`)** and **PowerShell 7 (`Core`)** on Windows. See [Support and verification scope](docs/README.md#support-and-verification-scope) for contributor prerequisites and the configurations actually tested.

---

## Key Features

- **Official Win32 Interop (`kernel32.dll` & `powrprof.dll`):** Uses `SetThreadExecutionState` and `CallNtPowerInformation`—never synthetic keystrokes (`SendKeys`) or mouse jigglers that interfere with active windows or trigger endpoint security alerts.
- **Composable & Thread-Safe:** Tracks thread execution states on per-thread stacks (safe across concurrent runspaces), merges stronger outer flags (such as `DisplayRequired`), and enforces frame ownership. Cleanup attempts to restore the prior state and retries once. If both attempts fail, PSAwake reports [pending restoration](docs/operations/troubleshooting.md#3-common-error-reference-fullyqualifiederrorid).
- **Preview and Confirmation:** `-WhatIf` previews changes without loading native types, and `-Confirm` asks before proceeding. `Invoke-WithAwake` uses a label rather than script-block source in PSAwake messages. This does not redact command lines, workload output, or transcripts.
- **Unprivileged OS-Wide Status (`Get-AwakeStatus`):** Queries `powrprof.dll` without elevation to report both active session locks and system-wide wake requests across all open terminals and apps.
- **Extended Type System & Custom Views:** Includes `.Types.ps1xml` computed properties (`PromptBadge`, `RemainingFormatted`, `IsAnyAwake`), sampled elapsed time, and `.Format.ps1xml` compact Table/List views.
- **Air-Gapped Ready:** Ships with `Build-PSAwakeInstaller.ps1` to compile a single-file, SHA-256-verified offline installer (`dist\Install-PSAwake.ps1`).

---

## Quick Installation

From a reviewed checkout, run the [small installer bootstrap](Install-PSAwakeVerified.ps1) with a trusted copy of Cosign v3 on `PATH`:

```powershell
.\Install-PSAwakeVerified.ps1
```

It resolves the latest stable release, verifies the signed checksum manifest and installer hash, then shows the evidence before asking you to type `INSTALL`. Use `-VerifyOnly` to check without installing, or `-Tag vX.Y.Z` to select an exact stable release. The bootstrap installs for the current user without importing the module or changing `$PROFILE`.

For [manual verification, offline installation, and `AllSigned` deployment](docs/operations/installation-and-deployment.md), see the deployment guide. Cosign is only needed for verifying release downloads; it is not a module runtime dependency.

---

## Commands & Aliases

| Command | Aliases | Purpose |
|---|---|---|
| `Start-Awake` | `awake` | Keeps Windows awake indefinitely, for a duration, until a target time, or while an existing local process runs. |
| `Invoke-WithAwake` | `iawake` | Wraps a `{ ScriptBlock }` or script/executable, or tracks processes started via a Windows shortcut, URI, or detached launcher. |
| `Get-AwakeStatus` | `awakestatus`, `gawake` | Reports session nesting depth, computed ETS properties, and OS-wide `powrprof.dll` flags. |
| `Export-AwakeAgentSkills` | — | Exports `AGENTS.md`, `CLAUDE.md`, and `.agents/skills/keep-alive/SKILL.md` for AI coding tools. |

---

## Usage Examples

### 1. Interactive Timers (`Start-Awake` / `awake`)

```powershell
# Keep system awake indefinitely (monitor can still sleep) until Ctrl+C
awake

# Keep both system and display awake for 90 minutes with a live countdown bar
awake 90 -DisplayOn

# Keep awake until 5:00 PM local time (rolls over to tomorrow if 17:00 already passed today)
awake -Until '17:00' -d

# Keep awake until a specific future local date/time (throws if timestamp is in the past)
Start-Awake -Until '2027-01-15 08:00' -DisplayOn
```

**Lock-aware display and process binding (v2.5.0 or later):** If running from a source checkout, import the local module as shown below. If the module is already installed and imported, skip the import line. To switch versions, start a fresh session rather than reloading a module that owns a wake request.

```powershell
Import-Module .\PSAwake.psd1

# Keep the system awake for two hours; let Windows turn off the display when locked
Start-Awake -Hours 2 -DisplayOn -AllowDisplayOffWhileLocked

# Keep the system awake while an existing local process runs (replace 1234 with its PID)
Start-Awake -ProcessId 1234
```

Lock awareness requires `-DisplayOn`. Locking releases only this invocation's display request; it does not stop the timer or release the system request. Process binding cannot be combined with a duration or `-Until`. Pressing `Ctrl+C` releases the request without stopping the target process. See the [User Guide](docs/operations/user-guide.md#11-start-awake-alias-awake) for details.

### 2. Wrapping Long-Running Tools (`Invoke-WithAwake` / `iawake`)

```powershell
# In a PSAwake source checkout, keep the system awake during local validation
iawake { .\Invoke-Build.ps1 -SkipPackage }

# Preview a read-only workload without running it or changing power state
Invoke-WithAwake -Name 'File inventory' -DisplayOn -WhatIf {
    Get-ChildItem -LiteralPath . -File
}

# Stream pipeline objects cleanly to CSV using -Quiet (suppresses stream 6 banners)
iawake -Quiet { Get-ChildItem C:\Logs -Recurse } | Export-Csv .\logs.csv -NoTypeInformation

# Preview a validated script file without running it
iawake -FilePath .\Invoke-Build.ps1 -WhatIf
```

Use `-LaunchTarget` (v2.6.0 or later) on the **local Windows client** for a Windows App shortcut:

```powershell
iawake -LaunchTarget '.\Cloud PC.lnk' -ProcessNameRegex '^msrdc$' -PickerMode Auto
```

This tracks the client process, not the Remote Desktop connection. In v2.7.0 or later, `-ReuseExistingProcess` can select a single eligible existing client without a picker, and `-Background` keeps the request running after you close the terminal normally. Use `Get-AwakeStatus -Requests` and `Stop-Awake -Id` for detached requests; use `Ctrl+C` for foreground waits. See [the two-desktop example](docs/operations/user-guide.md#24-run-two-windows-app-desktops-and-keep-awake-after-closing-powershell).

### 3. Inspecting Status & ETS Properties (`Get-AwakeStatus` / `awakestatus`)

```powershell
# Compact 7-column status table
awakestatus

# Project the built-in Summary PropertySet
awakestatus | Select-Object Summary

# Boolean check for scripts or conditional logic
if ((awakestatus).IsAnyAwake) {
    Write-Output 'An active session or OS wake request is present.'
}

# Built-in PowerShell conceptual & command help
Get-Help about_PSAwake
Get-Help Start-Awake -Full
```

---

## Documentation Index

Full systems engineering, architecture, verification, operations, and governance documentation lives under [`docs/`](docs/README.md). Start with the [PowerShell file map](docs/architecture/detailed-design.md#powershell-file-relationships), the [repository file map](docs/README.md#documentation-and-repository-support-files), or the [CI/CD and security gate overview](docs/architecture/system-architecture.md#6-local-build--cicd-pipeline-architecture).

---

## Local Development & Quality Gates

Run the four local gates: manifest validation and XML well-formedness, `PSScriptAnalyzer`, pinned Pester tests (including type and format registration and rendering), and offline installer compilation:

```powershell
.\Invoke-Build.ps1 -InstallTools -CheckFormat

# Enforce the >= 85% code coverage gate and inspect any uncovered lines
.\Invoke-Build.ps1 -Coverage -ShowMissed
```

See [Repository Tools](docs/governance/repository-tools.md) for the optional Git hook, offline tool tests, workflow helper, and release acceptance commands.

### AI Agent Bootstrapping & Skills Export

Export `AGENTS.md`, `CLAUDE.md`, and `.agents/skills/keep-alive/SKILL.md` to a separate workspace. Set `-Path` explicitly: the wrapper defaults to the repository root, where `-Force` could overwrite tracked guidance. Skill discovery depends on the agent tool.

```powershell
$workspace = '..\awake-workspace' # Replace with your intended workspace.
.\PSAwake.ps1 -ExportAgentSkills -Path $workspace

# Refresh existing exports and inspect the result. Review any local edits first.
.\PSAwake.ps1 -ExportAgentSkills -Path $workspace -Force -Confirm -PassThru

# Preview, then remove only unchanged marked files. Older unmarked exports are not adopted.
.\PSAwake.ps1 -ExportAgentSkills -Path $workspace -Clean -WhatIf
.\PSAwake.ps1 -ExportAgentSkills -Path $workspace -Clean
```

---

## Operational Scope & Limitations

- **Idle Sleep Only:** `SetThreadExecutionState` prevents *idle-triggered* system sleep and display power-off under the active Windows power plan. It does not block manual user sleep, hardware lid-close actions, or critical battery hibernation.
- **GPO Inactivity Lock Screens:** On enterprise/STIG-hardened endpoints, Group Policy (`Interactive logon: Machine inactivity limit`) monitors physical HID input separately from `SetThreadExecutionState`. Even if the lock screen engages, `PSAwake` keeps the underlying Windows session and background tasks awake and running.
- **Detached or Brokered Launches:** `Start-Process -Wait` can work for ordinary descendant trees. Use `iawake -LaunchTarget` when the shell broker or launcher breaks that tree. The wake request affects local idle power only; it does not change Remote Desktop idle or disconnect policy.

---

## Community & Security

- **Contributing:** See [CONTRIBUTING.md](CONTRIBUTING.md) for local setup and PR guidelines.
- **Security:** Report vulnerabilities privately via [SECURITY.md](SECURITY.md) (GitHub Security Advisories).
- **Support & Conduct:** See [SUPPORT.md](SUPPORT.md) and [CODE_OF_CONDUCT.md](CODE_OF_CONDUCT.md).
