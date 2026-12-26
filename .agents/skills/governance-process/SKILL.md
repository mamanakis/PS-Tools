---
name: governance-process
description: Execute code, test, build, packaging, and release changes in compliance with PSAwake coding standards, dual-edition PowerShell rules, and Invoke-Build.ps1 gates. Use whenever modifying PowerShell scripts, manifests, XML views, tests, or preparing commits/releases. Do not use for pure issue/PR prose drafting without code or release changes.
---

# Governance & Change Execution Process

Operationalize `AGENTS.md`, `CONTRIBUTING.md`, `docs/governance/coding-standards.md`, and `docs/governance/release-process.md` so every change passes local and CI verification with zero warnings.

For issue-to-PR sequencing and explicit approvals, use [contributor-workflow](../contributor-workflow/SKILL.md). This skill still owns the local quality-gate guidance.

## 1. Platform & Coding Constraints (`coding-standards.md`)

- **Headers & strictness:** Start scripts/modules with `#Requires -Version 5.1` (or the Pester `#Requires` header in test suites) and `Set-StrictMode -Version Latest`. Build/tool scripts set `$ErrorActionPreference = 'Stop'`; runtime module functions must never mutate caller `$ErrorActionPreference` or `$global:LASTEXITCODE`.
- **Dual-edition parity (`Desktop` 5.1 + `Core` 7+):**
  - Never use PS 7-only syntax (`?:`, `??`, `??=`, `&&`, `||`) or `$IsWindows` (undefined in 5.1; use `$env:OS -eq 'Windows_NT'`).
  - Prefer strongly typed generic collections (`List[T]`, `Stack[T]`, `ConcurrentDictionary[TKey,TValue]`) over `+=` in loops, explicit named parameters (`-LiteralPath`), and `CultureInfo::InvariantCulture` in XML/duration formatters.
  - Use `[System.Text.UTF8Encoding]::new($false)` / `($true)` with `[System.IO.File]::WriteAllText` for deterministic BOM control.
- **Analyzer & stream discipline:** Put `$null` on the left (`$null -ne $x`), emit diagnostic output via `Write-AwakeInfo` (Stream 6) respecting `-Quiet`, never call `Write-Host` in runtime/build commands, construct typed `ErrorRecord` instances, and never expose raw `ScriptBlock` text or secrets in transcripts.
- **Ask-First architectural boundaries:** Obtain explicit approval (and update `docs/architecture/adr/`) before changing Win32 state-merging, `$script:AwakeStacks`, P/Invoke signatures, or `PSAwake.Types.ps1xml` / `PSAwake.Format.ps1xml`.

## 2. Local Quality Gates (`Invoke-Build.ps1`)

Pinned tool versions and coverage targets live in `PSAwake.BuildSettings.psd1` (install missing tools once with `.\Invoke-Build.ps1 -InstallTools -CheckFormat -Coverage`).

1. **Normalize encodings, format, lint, test (>= 85% coverage), and build offline installer:**
   ```powershell
   .\Invoke-Build.ps1 -FixEncoding -Format -Coverage -ShowMissed -Verbosity Normal
   ```
   *(Do not combine `-Format` with `-CheckFormat`, or combine `-SkipStatic` with `-Format`/`-CheckFormat`/`-FixEncoding`. Wrap multi-minute runs in `iawake` per the `keep-alive` skill when appropriate.)*
2. **Dual-engine check:** Validate on both `powershell.exe` (5.1) and `pwsh.exe` (7+) when modifying module, test, or installer code.
3. **Staged formatting & docs checks before commit:**
   - Optional Git hook: `git config core.hooksPath .githooks` (invokes `tools\Test-PSAwakeStagedFormatting.ps1` read-only against the Git index).
   - Run `pwsh -NoProfile -File .\tools\Test-PSAwakeStagedFormatting.ps1` when PowerShell targets in `PSAwake.BuildSettings.psd1` are staged.
   - Run `python -B -m unittest discover -s tests/python` for contributor-tool fixtures.
   - Run `python tools/psawake_check_docs_links.py` and verify UTF-8 (no BOM) + LF on any `.md` files outside `Invoke-Build.ps1 -FixEncoding`'s explicit target list (including `.agents/**/*.md`).

## 3. Packaging & Release Readiness (`release-process.md`)

- **Installer smoke & acceptance:** Preview `.\dist\Install-PSAwake.ps1 -AddPromptBadge -WhatIf`; when changing `Build-PSAwakeInstaller.ps1` or installer logic, also run the [installer acceptance container](../../../docs/governance/repository-tools.md#run-installer-acceptance-locally).
- **Cutting a release:** Use [cut-release](../cut-release/SKILL.md) for interactive SemVer triage, version/changelog/`SECURITY.md` boilerplate updates, commit message generation, PR template population, and rehearsal/tag handoff:
  1. Update `ModuleVersion` and `PrivateData.PSData.ReleaseNotes` in `PSAwake.psd1`.
  2. Move `## [Unreleased]` items in `CHANGELOG.md` under `## [X.Y.Z] - YYYY-MM-DD` (stable tag builds reject `TBD` or empty sections) and update bottom comparison links.
  3. Run the [docs-coherency](../docs-coherency/SKILL.md) pass (including `Get-Help` rendering checks) and review the required security gate and the advisory Pinact age and Dependabot cooldown results.

For a routine commit message, use [draft-commit](../draft-commit/SKILL.md); keep AI drafting separate from publication.

## Guardrails

- **Never bypass quality gates:** All 4 `Invoke-Build.ps1` gates (Manifest/XML, 46-rule `PSScriptAnalyzer`, Pester + 85% coverage, Offline Installer) must pass with 0 warnings.
- **Never use synthetic inputs:** `SendKeys` and mouse jigglers are strictly prohibited (`ADR-001`).
