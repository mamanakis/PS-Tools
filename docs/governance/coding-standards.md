# PSAwake — Coding Standards & Repository Conventions

This document codifies the exact formatting, static analysis, encoding, error-handling, and testing standards enforced across `PSAwake`. Any agent or contributor generating or modifying files in this repository MUST adhere to these rules so all local and CI gates pass with zero warnings.

---

## 1. Engine Compatibility & Strictness

- **Minimum Version:** Every script and module file MUST begin with `#Requires -Version 5.1` (or `#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }` for the Pester suites).
- **Strict Mode:** All executable scripts and modules MUST enable `Set-StrictMode -Version Latest`.
- **Error Preference:** Build and orchestration scripts MUST set `$ErrorActionPreference = 'Stop'`. Module functions MUST avoid mutating the caller's global `$ErrorActionPreference`.
- **Dual-Edition Parity (Desktop 5.1 + Core 7+):**
  - Do NOT use PowerShell 7-only syntax (no ternary `?:`, no null-coalescing `??` / `??=`, no pipeline chain operators `&&` / `||`).
  - Use `[System.Collections.Generic.List[T]]::new()`, `[System.Collections.Generic.Stack[T]]::new()`, and `[System.Collections.Concurrent.ConcurrentDictionary[TKey, TValue]]::new()` over `+=` array concatenation in loops.
  - Use `[System.Text.UTF8Encoding]::new($false)` / `($true)` with `[System.IO.File]::WriteAllText` for deterministic BOM control across both 5.1 and 7+.
  - Avoid `$IsWindows` (undefined in Windows PowerShell 5.1); use `$env:OS -eq 'Windows_NT'`.

---

## 2. File Encodings & Line Endings

Enforced by `.editorconfig`, `.gitattributes`, and `Invoke-Build.ps1 -FixEncoding`:

| File Pattern | Encoding (Repo) | Line Ending | Indentation |
|---|---|---|---|
| `*.ps1`, `*.psm1`, `*.psd1` | UTF-8 (no BOM) | CRLF (`\r\n`) | 4 spaces |
| `*.ps1xml` | UTF-8 (no BOM) | CRLF (`\r\n`) | 2 spaces |
| `*.py` | UTF-8 (no BOM) | LF (`\n`) | 4 spaces |
| `*.yml`, `*.yaml` | UTF-8 (no BOM) | LF (`\n`) | 2 spaces |
| `*.md` (root, `docs/**`, `.github/**`), `en-US/*.help.txt`, `LICENSE`, `.editorconfig`, `.gitattributes`, `.gitignore`, `.githooks/*` | UTF-8 (no BOM) | LF (`\n`) | 4 spaces (or natural prose; ~80-col wrap in `.help.txt`) |
| Generated `dist/Install-PSAwake.ps1` and its installed module files | **UTF-8 with BOM** (`EF BB BF`) | CRLF (`\r\n`) | 4 spaces / 2 spaces |

> **Why UTF-8 with BOM on the installer and installed files?** Windows PowerShell 5.1 can read scripts without a BOM using the system ANSI code page. A BOM on the generated installer protects embedded text; a BOM on the installed payloads identifies the encoding of the bytes checked against the embedded hashes.

---

## 3. Formatting & Automated Enforcement

- **Formatter:** `Invoke-Formatter -ScriptDefinition ... -Settings .\PSScriptAnalyzerSettings.psd1`
- **Indentation:** 4 spaces (`Kind = 'space'`, `IndentationSize = 4`, `PipelineIndentation = 'IncreaseIndentationForFirstPipeline'`).
- **Whitespace:** Trim all trailing whitespace; end every file with a single final newline.
- **Pre-Commit Hook (`.githooks/pre-commit`):** Checks staged PowerShell files using both settings files from the Git index, and staged workflow YAML using the checkout's Python checker. It never writes the worktree or stages changes. Use `Invoke-Build.ps1 -Format` separately, then review and stage the intended hunks.
- **Shared format and lint gates:** PR CI and releases call `Invoke-Build.ps1 -CheckFormat`. [`PSAwake.BuildSettings.psd1`](../../PSAwake.BuildSettings.psd1) defines the file targets, tool pins, and coverage floor. `PSScriptAnalyzerSettings.psd1` defines the analysis rules.

---

## 4. PSScriptAnalyzer Policy (`PSScriptAnalyzerSettings.psd1`)

CI and `Invoke-Build.ps1` fail on any `Error` or `Warning` finding across **46 explicitly enabled rules**:

### Security & Safety (10 rules)
- `PSAvoidUsingConvertToSecureStringWithPlainText`
- `PSAvoidUsingInvokeExpression`
- `PSAvoidUsingPlainTextForPassword`
- `PSAvoidUsingUsernameAndPasswordParams`
- `PSUsePSCredentialType`
- `PSAvoidUsingComputerNameHardcoded`
- `PSAvoidGlobalAliases`
- `PSAvoidGlobalFunctions`
- `PSAvoidGlobalVars`
- `PSAvoidOverwritingBuiltInCmdlets`

### Cmdlet & Function Design (16 rules)
- `PSUseApprovedVerbs`
- `PSUseSingularNouns`
- `PSUseOutputTypeCorrectly`
- `PSUseCmdletCorrectly`
- `PSUseProcessBlockForPipelineCommand`
- `PSUseShouldProcessForStateChangingFunctions`
- `PSUseSupportsShouldProcess`
- `PSShouldProcess`
- `PSAvoidShouldContinueWithoutForce`
- `PSAvoidDefaultValueForMandatoryParameter`
- `PSAvoidDefaultValueSwitchParameter`
- `PSAvoidNullOrEmptyHelpMessageAttribute`
- `PSReservedCmdletChar`
- `PSReservedParams`
- `PSReviewUnusedParameter`
- `PSProvideCommentHelp` (`ExportedOnly = $true`, `BlockComment = $true`, `Placement = 'begin'`)

### Correctness & Bug Prevention (12 rules)
- `PSAvoidAssignmentToAutomaticVariable`
- `PSAvoidInvokingEmptyMembers`
- `PSAvoidUsingEmptyCatchBlock`
- `PSAvoidUsingWMICmdlet`
- `PSMisleadingBacktick`
- `PSPossibleIncorrectComparisonWithNull` (always put `$null` on the left: `$null -ne $x`)
- `PSPossibleIncorrectUsageOfAssignmentOperator`
- `PSPossibleIncorrectUsageOfRedirectionOperator`
- `PSUseCompatibleSyntax`
- `PSUseDeclaredVarsMoreThanAssignments`
- `PSUseLiteralInitializerForHashtable`
- `PSAvoidUsingPositionalParameters`

### Style, Streams & Manifest Hygiene (8 rules)
- `PSAvoidTrailingWhitespace`
- `PSAvoidUsingCmdletAliases` (never use aliases like `%`, `?`, `dir`, `cd` in scripts)
- `PSAvoidUsingWriteHost` (use `Write-Information` instead)
- `PSUseConsistentIndentation` (4 spaces, `IncreaseIndentationForFirstPipeline`)
- `PSUseBOMForUnicodeEncodedFile`
- `PSAvoidUsingDeprecatedManifestFields`
- `PSMissingModuleManifestField`
- `PSUseToExportFieldsInManifest`

---

## 5. Cmdlet, Help, Stream & Error-Handling Standards

1. **Function Signatures & Help:**
   - Every function (public and private) MUST declare `[CmdletBinding()]` and `[OutputType(...)]`.
   - State-changing public functions (`Start-Awake`, `Invoke-WithAwake`, `Stop-Awake`) MUST declare `SupportsShouldProcess = $true` and guard side effects with `if ($PSCmdlet.ShouldProcess($target, $action))`.
   - Exported functions MUST include complete comment-based help (`.SYNOPSIS`, `.DESCRIPTION`, `.PARAMETER`, and `.EXAMPLE`, with optional `.LINK` cross-references to `about_PSAwake` and `docs/operations/user-guide.md`) placed at the `begin` of the function.
2. **Named Parameters Only:**
   - Always pass explicit parameter names and prefer `-LiteralPath` everywhere to avoid wildcard bracket issues.
3. **Stream Discipline:**
   - Emit status/lifecycle messages via `Write-Information` (Stream 6) through `Write-AwakeInfo` (in module) or `Write-GateBanner` (in `Invoke-Build.ps1`).
   - Never pollute Stream 1 (Success/Pipeline) with status text; reserve Stream 1 strictly for return values (`PSAwake.Status`, `PSAwake.Request`, `[bool]`, workload output, `[System.IO.FileInfo]`, `PSAwake.BuildResult`).
4. **Structured Error Handling:**
   - Construct typed `[System.Management.Automation.ErrorRecord]::new($exception, $errorId, $category, $targetObject)` for all domain errors so callers and tests can match on `FullyQualifiedErrorId`.
   - Never use empty `catch {}` blocks in production scripts (the `$PROFILE` prompt wrapper string inside `Build-PSAwakeInstaller.ps1` is emitted as a literal string, not analyzed as a build-script catch block).
   - In `finally` blocks, isolate cleanup errors so they never overwrite a terminating exception thrown in `try`.
5. **Secret & Transcript Safety:**
   - Never pass raw `ScriptBlock.ToString()` into `ShouldProcess` target/action strings or `Write-Information` messages.

---

## 6. Manifest & XML Standards

- **`PSAwake.psd1`:**
  - Explicit arrays for `FunctionsToExport` and `AliasesToExport`; empty `@()` for `CmdletsToExport` and `VariablesToExport`. Zero `*` wildcards.
  - `PrivateData.PSData` MUST include `Tags`, `LicenseUri`, `ProjectUri`, and `ReleaseNotes`.
- **`PSAwake.Types.ps1xml` & `PSAwake.Format.ps1xml`:**
  - Must parse cleanly via `[xml](Get-Content -LiteralPath ... -Raw)` with a UTF-8 XML declaration. This checks well-formedness, not validation against a schema. Pester tests registration and behavior separately.
  - All `ScriptProperty` and `ScriptBlock` formatters MUST use `[System.Globalization.CultureInfo]::InvariantCulture` for numeric/duration formatting.

---

## 7. Repository Tool Conventions

- Name executable PowerShell tools `Verb-PSAwakeNoun.ps1`, using approved verbs.
  Name Pester containers `PSAwake.<Scope>.Tests.ps1`. Keep PowerShell tools in
  the shared analyzer/formatter target list.
- Name Python tools `psawake_<purpose>.py` and test files `test_psawake_*.py`.
  Use Python 3.10+, four spaces, `snake_case`, standard-library dependencies, a
  module docstring, and `--help` on command-line checkers. Keep checker verdicts
  deterministic and report failures with file/line information when available.
- Document script parameters and examples in PowerShell comment-based help, and
  keep the [Repository Tools](repository-tools.md) index current. Update internal
  callers and add offline regression coverage when tool contracts change.

## Related Documents

- [Verification & Test Strategy](../verification/test-strategy.md)
- [Release Process](release-process.md)
- [Contributing Guide (`CONTRIBUTING.md`)](../../CONTRIBUTING.md)
