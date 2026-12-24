# PSAwake

[![PSAwake CI](https://github.com/mamanakis/PS-Tools/actions/workflows/ci.yml/badge.svg)](https://github.com/mamanakis/PS-Tools/actions/workflows/ci.yml)
![PowerShell 5.1 | 7+](https://img.shields.io/badge/PowerShell-5.1%20%7C%207%2B-5391FE?logo=powershell&logoColor=white)
![Platform Windows](https://img.shields.io/badge/Platform-Windows-0078D6?logo=windows&logoColor=white)
![License MIT](https://img.shields.io/badge/License-MIT-green)

A lightweight, pure-PowerShell **keep-alive (`caffeinate` / PowerToys Awake alternative)** module for Windows that prevents idle-triggered system sleep and display timeout—with **zero external dependencies** and **no Administrator privileges required**.

Supports **Windows PowerShell 5.1 (`Desktop`)** and **PowerShell 7 (`Core`)** on Windows. Release jobs record the exact Windows build and PowerShell version tested; they do not certify every Windows or PowerShell 7 version. See [Release Process](docs/governance/release-process.md#3-tagging--automated-publishing-releaseyml).

---

## Key Features

- **Official Win32 Interop (`kernel32.dll` & `powrprof.dll`):** Uses `SetThreadExecutionState` and `CallNtPowerInformation`—never synthetic keystrokes (`SendKeys`) or mouse jigglers that interfere with active windows or trigger endpoint security alerts.
- **Composable & Thread-Safe:** Tracks thread execution states on per-thread stacks (safe across concurrent runspaces), merges stronger outer flags (such as `DisplayRequired`), enforces frame ownership, and restores the exact prior Win32 state in `finally` blocks.
- **Transcript & Secret Safe:** Evaluates `-WhatIf` / `ShouldProcess` before loading native types and uses safe labels (`-Name`) so raw `ScriptBlock` secrets never leak into logs.
- **Unprivileged OS-Wide Status (`Get-AwakeStatus`):** Queries `powrprof.dll` without elevation to report both active session locks and system-wide wake requests across all open terminals and apps.
- **Extended Type System & Custom Views:** Includes `.Types.ps1xml` computed properties (`PromptBadge`, `RemainingFormatted`, `Elapsed`, `IsAnyAwake`) and `.Format.ps1xml` compact Table/List views.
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
| `Invoke-WithAwake` | `iawake` | Wraps a `{ ScriptBlock }` or `.ps1`/`.exe`/`.cmd`/`.bat`/`.com` file and restores prior state on exit. |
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

**Lock-aware display and process binding (v2.5.0 or later):** If running from a source checkout, import the local module as shown below. If the module is already installed and imported, skip the import line.

```powershell
Import-Module .\PSAwake.psd1 -Force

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

Full systems engineering, architecture, verification, operations, and governance documentation lives under [`docs/`](docs/README.md). Start with the [PowerShell file map](docs/architecture/detailed-design.md#powershell-file-relationships), the [repository support map](docs/README.md#documentation-and-repository-support-files), or the [CI/CD and advisory security overview](docs/architecture/system-architecture.md#6-local-build--cicd-pipeline-architecture).

| Section | Documents |
|---|---|
| **Operations & Usage** | [User Guide](docs/operations/user-guide.md) · [Installation & Deployment](docs/operations/installation-and-deployment.md) · [Troubleshooting](docs/operations/troubleshooting.md) |
| **Requirements** | [Software Requirements (SRS)](docs/requirements/srs.md) · [Behavioral Specification](docs/requirements/behavioral-spec.md) |
| **Architecture & Design** | [System Architecture](docs/architecture/system-architecture.md) · [Detailed Design](docs/architecture/detailed-design.md) · [Architecture Decision Records (ADRs)](docs/architecture/adr/README.md) |
| **Verification & Quality** | [Test Strategy](docs/verification/test-strategy.md) · [Traceability Matrix (RTM)](docs/verification/traceability-matrix.md) |
| **Governance** | [Coding Standards](docs/governance/coding-standards.md) · [Release Process](docs/governance/release-process.md) · [Changelog](CHANGELOG.md) |

---

## Local Development & Quality Gates

Run all four validation gates locally (Manifest/XML schema, `PSScriptAnalyzer`, pinned Pester unit & sandboxed installer tests, and offline installer compilation):

```powershell
.\Invoke-Build.ps1 -InstallTools -CheckFormat

# Enforce the >= 85% code coverage gate and inspect any uncovered lines
.\Invoke-Build.ps1 -Coverage -ShowMissed
```

See [Repository Tools](docs/governance/repository-tools.md) for the optional Git hook, offline tool tests, workflow helper, and release acceptance commands.

### AI Agent Bootstrapping & Skills Export

Generate `AGENTS.md`, `CLAUDE.md`, and `.agents/skills/keep-alive/SKILL.md` in any workspace so AI coding assistants can bootstrap PSAwake rules and keep-alive workflows:

```powershell
# Export agent configuration and skill files via the primary CLI wrapper
.\PSAwake.ps1 -ExportAgentSkills

# Overwrite existing files and inspect the structured export summary
.\PSAwake.ps1 -ExportAgentSkills -Force -PassThru

# Preview removal of unchanged files created by PSAwake
.\PSAwake.ps1 -ExportAgentSkills -Clean -WhatIf

# Remove unchanged marked files only; older unmarked exports are not adopted
.\PSAwake.ps1 -ExportAgentSkills -Clean
```

---

## Operational Scope & Limitations

- **Idle Sleep Only:** `SetThreadExecutionState` prevents *idle-triggered* system sleep and display power-off under the active Windows power plan. It does not block manual user sleep, hardware lid-close actions, or critical battery hibernation.
- **GPO Inactivity Lock Screens:** On enterprise/STIG-hardened endpoints, Group Policy (`Interactive logon: Machine inactivity limit`) monitors physical HID input separately from `SetThreadExecutionState`. Even if the lock screen engages, `PSAwake` keeps the underlying Windows session and background tasks awake and running.
- **Detached Child Processes:** When wrapping a launcher that spawns a background GUI process and exits immediately, pass `-Wait` (e.g., `iawake { Start-Process .\setup.exe -Wait }`) so the wake lock persists until the child process exits. See [Troubleshooting](docs/operations/troubleshooting.md) for details.

---

## Community & Security

- **Contributing:** See [CONTRIBUTING.md](CONTRIBUTING.md) for local setup and PR guidelines.
- **Security:** Report vulnerabilities privately via [SECURITY.md](SECURITY.md) (GitHub Security Advisories).
- **Support & Conduct:** See [SUPPORT.md](SUPPORT.md) and [CODE_OF_CONDUCT.md](CODE_OF_CONDUCT.md).
