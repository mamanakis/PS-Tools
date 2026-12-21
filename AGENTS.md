# PSAwake Agent Rules & Context Directory

Welcome! This is **PSAwake** (v2.4.0), a lightweight, zero-dependency, pure-PowerShell utility that uses official Windows Power Management APIs (`kernel32.dll` and `powrprof.dll`) to prevent idle system sleep and display power-offs.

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
