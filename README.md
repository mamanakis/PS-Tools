# PSAwake

[![PSAwake CI](https://github.com/mamanakis/PS-Tools/actions/workflows/ci.yml/badge.svg)](https://github.com/mamanakis/PS-Tools/actions/workflows/ci.yml)
![PowerShell 5.1 | 7+](https://img.shields.io/badge/PowerShell-5.1%20%7C%207%2B-5391FE?logo=powershell&logoColor=white)
![Platform Windows](https://img.shields.io/badge/Platform-Windows-0078D6?logo=windows&logoColor=white)
![License MIT](https://img.shields.io/badge/License-MIT-green)

A lightweight, pure-PowerShell **keep-alive (`caffeinate` / PowerToys Awake alternative)** module for Windows that prevents idle-triggered system sleep and display timeout—with **zero external dependencies** and **no Administrator privileges required**.

Compatible with both **Windows PowerShell 5.1 (`Desktop`)** and **PowerShell 7+ (`Core`)**.

---

## Key Features

- **Official Win32 Interop (`kernel32.dll` & `powrprof.dll`):** Uses `SetThreadExecutionState` and `CallNtPowerInformation`—never synthetic keystrokes (`SendKeys`) or mouse jigglers that interfere with active windows or trigger endpoint security alerts.
- **Composable & Thread-Safe:** Tracks thread execution states on per-thread stacks (safe across concurrent runspaces), merges stronger outer flags (such as `DisplayRequired`), enforces frame ownership, and restores the exact prior Win32 state in `finally` blocks.
- **Transcript & Secret Safe:** Evaluates `-WhatIf` / `ShouldProcess` before loading native types and uses safe labels (`-Name`) so raw `ScriptBlock` secrets never leak into logs.
- **Unprivileged OS-Wide Status (`Get-AwakeStatus`):** Queries `powrprof.dll` without elevation to report both active session locks and system-wide wake requests across all open terminals and apps.
- **Extended Type System & Custom Views:** Includes `.Types.ps1xml` computed properties (`PromptBadge`, `RemainingFormatted`, `Elapsed`, `IsAnyAwake`) and `.Format.ps1xml` compact Table/List views.
- **Air-Gapped Ready:** Ships with `Build-PSAwakeInstaller.ps1` to compile a single-file, SHA-256-verified offline installer (`dist\Install-PSAwake.ps1`).

---

## Repository Layout

```text
PSAwake/
├── PSAwake.psd1                  # Module manifest (v2.2.0, PSData tags, lazy-load exports)
├── PSAwake.psm1                  # Core module implementation & argument completers
├── PSAwake.Types.ps1xml          # ETS computed properties & Summary PropertySet
├── PSAwake.Format.ps1xml         # Compact Table and List views for PSAwake.Status
├── PSAwake.Tests.ps1             # Pester 5+ unit & sandboxed installer integration tests
├── PSScriptAnalyzerSettings.psd1 # Strict PowerShell 5.1 & 7.4 static analysis rules
├── Build-PSAwakeInstaller.ps1    # Compiles single-file dist\Install-PSAwake.ps1
├── Invoke-Build.ps1              # Local 4-gate runner (Manifest, Lint, Pester, Package)
├── .github/workflows/ci.yml      # Matrix CI pipeline (PS 7 Core + Windows PS 5.1 Desktop)
└── README.md                     # Module documentation
```

---

## Installation

### Quick Web Install (`irm | iex`)

Install the latest release directly from GitHub Releases in Windows PowerShell 5.1 or PowerShell 7+:

```powershell
# Default CurrentUser install (PS 5.1 + PS 7+)
irm https://github.com/mamanakis/PS-Tools/releases/latest/download/Install-PSAwake.ps1 | iex

# Install with the live $PROFILE prompt badge enabled
& ([scriptblock]::Create((irm https://github.com/mamanakis/PS-Tools/releases/latest/download/Install-PSAwake.ps1))) -AddPromptBadge
```

### Option A: Single-Script Offline / Workstation Installer (Recommended)

Build (or download from CI artifacts) `Install-PSAwake.ps1` to deploy `PSAwake` across both Windows PowerShell 5.1 and PowerShell 7+ and optionally wire up your `$PROFILE` prompt badge:

```powershell
# Compile the self-contained installer from source
.\Build-PSAwakeInstaller.ps1

# Install for CurrentUser (PS 5.1 + PS 7+) and add the live prompt indicator
.\dist\Install-PSAwake.ps1 -AddPromptBadge

# Clean uninstall (removes module folders and cleans $PROFILE markers)
.\dist\Install-PSAwake.ps1 -Uninstall
```

### Option B: Manual Module Copy

Place the runtime files (`PSAwake.psd1`, `PSAwake.psm1`, `PSAwake.Types.ps1xml`, `PSAwake.Format.ps1xml`) inside your user `Modules` path for zero-overhead lazy-loading:

```powershell
$modDir = Join-Path ($env:PSModulePath -split ';' | Select-Object -First 1) 'PSAwake\2.2.0'
New-Item -Path $modDir -ItemType Directory -Force
Copy-Item .\PSAwake.psd1, .\PSAwake.psm1, .\PSAwake.Types.ps1xml, .\PSAwake.Format.ps1xml -Destination $modDir
Import-Module PSAwake -Force
```

---

## Commands & Aliases

| Command | Aliases | Purpose |
|---|---|---|
| `Start-Awake` | `awake` | Keeps Windows awake indefinitely, for a duration, or until a local target time. |
| `Invoke-WithAwake` | `iawake` | Wraps a `{ ScriptBlock }` or `.ps1`/`.exe`/`.cmd`/`.bat`/`.com` file and restores prior state on exit. |
| `Get-AwakeStatus` | `awakestatus`, `gawake` | Reports session nesting depth, computed ETS properties, and OS-wide `powrprof.dll` flags. |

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

### 2. Wrapping Long-Running Tools (`Invoke-WithAwake` / `iawake`)

```powershell
# Keep system awake only while a build, scan, or deployment runs
iawake { terraform apply -auto-approve }

# Provide a safe label for transcripts/-WhatIf and keep the monitor on
Invoke-WithAwake -Name 'Nightly Backup' -DisplayOn {
    robocopy D:\Data E:\Backup /MIR /Z
}

# Stream pipeline objects cleanly to CSV using -Quiet (suppresses stream 6 banners)
iawake -Quiet { Get-ChildItem C:\Logs -Recurse } | Export-Csv .\logs.csv -NoTypeInformation

# Execute a validated script or binary file with arguments
iawake -FilePath .\deploy.cmd -ArgumentList 'production', '--verify'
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
```

---

## Optional `$PROFILE` Prompt Indicator

Using `-AddPromptBadge` with `Install-PSAwake.ps1` (or pasting the snippet below into `$PROFILE`) displays `[AWAKE]` / `[AWAKE+DISP]` (green) only when a `PSAwake` command is currently active in the session, and otherwise leaves the default prompt unchanged:

```powershell
if (-not (Test-Path Variable:\Global:__OriginalPrompt)) {
    $global:__OriginalPrompt = $function:prompt
}

function global:prompt {
    try {
        $st = Get-AwakeStatus -ErrorAction SilentlyContinue
        if ($st -and $st.IsSessionActive -and $st.PromptBadge) {
            Write-Host "$($st.PromptBadge) " -NoNewline -ForegroundColor Green
        }
    }
    catch {}

    & $global:__OriginalPrompt
}
```

---

## Local Development & Quality Gates

Run all four validation gates locally (Manifest/XML schema, `PSScriptAnalyzer`, Pester 5+/6+ unit & sandboxed installer tests, and offline installer compilation):

```powershell
.\Invoke-Build.ps1

# Enforce the >= 85% code coverage gate and inspect any uncovered lines
.\Invoke-Build.ps1 -Coverage -ShowMissed
```

---

## Operational Scope & Limitations

- **Idle Sleep Only:** `SetThreadExecutionState` prevents *idle-triggered* system sleep and display power-off under the active Windows power plan. It does not block manual user sleep, hardware lid-close actions, or critical battery hibernation.
- **GPO Inactivity Lock Screens:** On enterprise/STIG-hardened endpoints, Group Policy (`Interactive logon: Machine inactivity limit`) monitors physical HID input separately from `SetThreadExecutionState`. Even if the lock screen engages, `PSAwake` keeps the underlying Windows session and background tasks awake and running.
- **Detached Child Processes:** When wrapping a launcher that spawns a background GUI process and exits immediately, pass `-Wait` (e.g., `iawake { Start-Process .\setup.exe -Wait }`) so the wake lock persists until the child process exits.

---

## Community & Security

- **Contributing:** See [CONTRIBUTING.md](CONTRIBUTING.md) for local setup and PR guidelines.
- **Security:** Report vulnerabilities privately via [SECURITY.md](SECURITY.md) (GitHub Security Advisories).
- **Support & Conduct:** See [SUPPORT.md](SUPPORT.md) and [CODE_OF_CONDUCT.md](CODE_OF_CONDUCT.md).
