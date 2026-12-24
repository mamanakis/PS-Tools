# PSAwake Agent Rules & Context Directory

**PSAwake** is a Windows keep-alive module with inline Win32 interop and no external module runtime dependencies. It requests that Windows defer idle system sleep and display timeout.

## 🛠 Tech Stack & Platform Constraints
- **Platform:** Windows ONLY (`$env:OS -eq 'Windows_NT'`). On non-Windows OS, fail-fast with `PlatformNotSupported`.
- **PowerShell Versions:** 100% feature parity and compatibility required for both:
  1. **Windows PowerShell 5.1 (Desktop)**
  2. **PowerShell 7 (Core)**
- **Contributor builds:** The pinned Pester 6 toolchain requires Windows PowerShell 5.1 or PowerShell 7.4 or later on Windows. This does not change module runtime compatibility.
- **Syntax Compatibility Rules:**
  - Do NOT use PowerShell 7-only syntax (e.g., no ternary operators `?:`, no null-coalescing `??`, no pipeline chains `&&` / `||`).
  - Keep everything compatible with 5.1 Desktop.
- **Dependencies:** **Zero external runtime dependencies** (no NuGet, no external binaries). Only inline C# interop loaded lazily via `Add-Type`.

## 📁 Repository Layout
- In a PSAwake source checkout, start with `docs/README.md` for the repository file map and documentation.
- Ordinary Pester tests, exact-installer acceptance, and Python tooling fixtures are separate under `tests/`. Use the build for ordinary Pester tests and the explicit container for acceptance.
- `PSAwake.psd1` declares the module version and public exports. `PSAwake.BuildSettings.psd1` defines contributor tool pins and the shared coverage floor.
- In an installed module or a workspace with only these exported files, use `Get-Help about_PSAwake` for shipped help. Contributor scripts are available in the source checkout.

## 🚨 Guidelines & Rules of Engagement

### ALWAYS:
- Run `.\Invoke-Build.ps1 -Format` to ensure files adhere to the strict formatting settings in `PSScriptAnalyzerSettings.psd1`.
- Run Pester tests and enforce the shared coverage floor from `PSAwake.BuildSettings.psd1` using:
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
