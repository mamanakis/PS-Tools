<#
.SYNOPSIS
    Generates AI Agent configuration files and skills metadata for the repository.
.DESCRIPTION
    Automates the creation of AGENTS.md, CLAUDE.md, and the .agents/skills/keep-alive/SKILL.md
    files so that AI coding assistants and automation agents can immediately bootstrap.
.PARAMETER Clean
    Removes existing agent configurations and directories if specified.
#>
[CmdletBinding()]
param (
    [switch]$Clean
)

$AgentDir = Join-Path $PSScriptRoot ".agents"
$SkillsDir = Join-Path $AgentDir "skills\keep-alive"
$AgentsFile = Join-Path $PSScriptRoot "AGENTS.md"
$ClaudeFile = Join-Path $PSScriptRoot "CLAUDE.md"
$SkillFile = Join-Path $SkillsDir "SKILL.md"

if ($Clean) {
    Write-Information "Cleaning existing agent metadata files..." -InformationAction Continue
    if (Test-Path $AgentDir) { Remove-Item -Path $AgentDir -Recurse -Force }
    if (Test-Path $AgentsFile) { Remove-Item -Path $AgentsFile -Force }
    if (Test-Path $ClaudeFile) { Remove-Item -Path $ClaudeFile -Force }
    return
}

# 1. Create the Directory Structure
if (-not (Test-Path $SkillsDir)) {
    New-Item -ItemType Directory -Path $SkillsDir -Force | Out-Null
}

# 2. Define AGENTS.md Content
$AgentsContent = @'
# PSAwake Agent Rules & Context Directory

Welcome! This is **PSAwake** (v2.2.0), a lightweight, zero-dependency, pure-PowerShell utility that uses official Windows Power Management APIs (`kernel32.dll` and `powrprof.dll`) to prevent idle system sleep and display power-offs.

## 🛠 Tech Stack & Platform Constraints
- **Platform:** Windows ONLY (`$env:OS -eq 'Windows_NT'`). On non-Windows OS, fail-fast with `PlatformNotSupported`.
- **PowerShell Versions:** 100% feature parity and compatibility required for both:
  1. **Windows PowerShell 5.1 (Desktop)** (`.NET Framework 4.x`)
  2. **PowerShell 7+ (Core)** (`.NET 6/8+`)
- **Syntax Compatibility Rules:** 
  - Do NOT use PowerShell 7-only syntax (e.g., no ternary operators `?:`, no null-coalescing `??`, no pipeline chains `&&` / `||`).
  - Keep everything compatible with 5.1 Desktop.
- **Dependencies:** **Zero external runtime dependencies** (no NuGet, no external binaries). Only inline C# interop loaded lazily via `Add-Type`.

## 📁 Repository Layout
- `PSAwake.psd1` / `PSAwake.psm1`: Primary module manifest and script module.
- `PSAwake.Types.ps1xml` / `PSAwake.Format.ps1xml`: ETS computed properties and CLI presentation views.
- `PSAwake.Tests.ps1`: Full Pester test suite (14 `Describe` blocks).
- `Build-PSAwakeInstaller.ps1`: Compiles the offline, self-contained `dist\Install-PSAwake.ps1` installer.
- `Invoke-Build.ps1`: Local build gate orchestrator (Linter, Manifest check, Pester runner, Coverage check, Installer build).
- `docs/`: Comprehensive V-model architecture, detailed design, requirements, and operations documentation.
- `en-US/about_PSAwake.help.txt`: Native conceptual help file.

## 🚨 Guidelines & Rules of Engagement

### ALWAYS:
- Run `.\Invoke-Build.ps1 -Format` to ensure files adhere to the strict formatting settings in `PSScriptAnalyzerSettings.psd1`.
- Run Pester tests and enforce the **coverage gate (>= 85%)** using:
  ```powershell
  .\Invoke-Build.ps1 -Coverage -ShowMissed
  ```
- Ensure file encodings align with `.gitattributes` and `.editorconfig`:
  - UTF-8 (no BOM), **CRLF** for `.ps1`, `.psm1`, `.psd1`, and `.ps1xml`.
  - UTF-8 (no BOM), **LF** for `.md`, YAML, and help `.txt` files.
- Put `$null` on the left of comparison operators (e.g., `$null -ne $variable`).
- Log diagnostic messages to **Stream 6 (Write-Information)** via `Write-AwakeInfo`, respecting the `-Quiet` flag. Do NOT use `Write-Host` within runtime commands.

### ASK FIRST:
- Making changes to the underlying Win32 state-merging, thread-local lock stack structure (`$script:AwakeStacks`), or P/Invoke signatures.
- Modifying default XML types or format views.

### NEVER:
- Use synthetic inputs like `SendKeys` or mouse jigglers.
- Modify the global `$ErrorActionPreference` or write properties to automatic variables like `$global:LASTEXITCODE` (use return-object models instead).
- Expose raw scriptblocks or passwords in transcripts.

## 🏗 Common Developer Workflows

### Running Quality Gates Locally:
```powershell
# Format, check linting, run tests, compile installer
.\Invoke-Build.ps1 -FixEncoding -Format -Coverage -Verbosity Normal
```

### Compiling and Testing the Offline Installer:
```powershell
# Compile the installer
.\Build-PSAwakeInstaller.ps1
# Preview sandboxed installation
.\dist\Install-PSAwake.ps1 -AddPromptBadge -WhatIf
```
'@

# 3. Define CLAUDE.md Content
$ClaudeContent = @'
# Claude Code Guidelines - PSAwake

This project is a Windows API-based sleep prevention module compatible with Windows PowerShell 5.1 and PowerShell 7+.

## Build and Validation Commands
- **Run build gate (Lint, format, tests, coverage):** `powershell -ExecutionPolicy Bypass -File .\Invoke-Build.ps1 -Coverage`
- **Format files:** `powershell -ExecutionPolicy Bypass -File .\Invoke-Build.ps1 -Format`
- **Build installer:** `powershell -ExecutionPolicy Bypass -File .\Build-PSAwakeInstaller.ps1`

## Style & Code Structure
- **Windows Only:** Use `[Runtime.InteropServices.OSPlatform]::Windows` or check `$env:OS` to ensure OS compliance.
- **PS 5.1 Parity:** Do not write modern C# or PS7 language features (no ternary, null-coalescing, switch-file, or parallel pipelines).
- **P/Invoke:** All C# Interop must be declared using `Add-Type` dynamically inside helper functions to preserve clean import state.
- **Output:** Avoid `Write-Host` or `Write-Output` for internal logging. Always route debugging and execution trace data through `Write-Information` (Stream 6) via `Write-AwakeInfo`.
- **Comparisons:** Always put `$null` on the left of comparisons: `$null -eq $Var`.
- **Line Endings:** Scripts (`.ps1`, `.psm1`, `.psd1`, `.ps1xml`) must be saved with **CRLF** line endings. Document files (`.md`, `.txt`) must be saved with **LF** line endings.
- **Error Action:** Do not override `$ErrorActionPreference` globally; use local `-ErrorAction` parameters.
'@

# 4. Define SKILL.md Content
$SkillContent = @'
# Skill: Long-Running Keep-Alive (via PSAwake)

This skill enables an AI agent to protect long-running background tasks, integration tests, or compilation loops from being interrupted by Windows idle-sleep or screen timeouts on the developer's host machine.

## 💡 Description
This skill leverages the repository's native `PSAwake` keep-alive engine to temporarily acquire a Win32 thread-local wake lock for the duration of an executed scriptblock or process command.

## 🎯 When to Use
- When you are commanded to run heavy tasks (e.g., `.\Invoke-Build.ps1 -Coverage` or complex Terraform deployments) that will take more than 2-3 minutes to execute.
- When running unattended automation on a Windows workstation where domain Group Policies (GPOs) might forcefully log off or sleep inactive sessions.

## ⚙️ How to Activate and Execute

### Step 1: Import the Local Module
Before running the intensive workload, locate the directory and import the module manifest:
```powershell
Import-Module .\PSAwake.psd1 -Force
```

### Step 2: Wrap the Workload in a Wake Lock
Use `Invoke-WithAwake` (or its alias `iawake`) to execute the long-running process safely. This merges execution flags and guarantees a clean state restore even on error or terminal cancellation.

#### Example A: Wrapping a Local Build/Test Script
```powershell
iawake -Name "Full Verification Suite" -DisplayOn {
    .\Invoke-Build.ps1 -FixEncoding -Format -Coverage -Verbosity Normal
}
```

#### Example B: Running a CLI Tool With Arguments
```powershell
iawake -Name "Database Migration" -DisplayOn {
    npm run migrate -- --force
}
```

#### Example C: Keeping Awake until a Specific Hour (e.g., end of workday)
If you want to keep the current session open for interactive tasks:
```powershell
Start-Awake -Until '17:00' -DisplayOn
```

## 🛡 Fault Tolerance & Safety
- **Ctrl+C Handling:** If you or the parent process interrupts execution, the underlying `finally` block in the stack automatically restores the previous Win32 sleep state.
- **Error Preservation:** If the nested script block fails, the wake lock is released immediately, and the original workload exception is propagated without being masked.
'@

# Write Files with exact matching encoding configurations
[System.IO.File]::WriteAllText($AgentsFile, $AgentsContent, [System.Text.UTF8Encoding]::new($false))
[System.IO.File]::WriteAllText($ClaudeFile, $ClaudeContent, [System.Text.UTF8Encoding]::new($false))
[System.IO.File]::WriteAllText($SkillFile, $SkillContent, [System.Text.UTF8Encoding]::new($false))

Write-Information "Successfully generated Agent Context and Skills under .agents/ directory!" -InformationAction Continue
