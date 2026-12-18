# PSAwake — Coding Standards & Repository Conventions

This document codifies the exact formatting, static analysis, encoding, error-handling, and testing standards enforced across `PSAwake`. Any agent or contributor generating or modifying files in this repository MUST adhere to these rules so all local and CI gates pass with zero warnings.

---

## 1. Engine Compatibility & Strictness

- **Minimum Version:** Every script and module file MUST begin with `#Requires -Version 5.1` (or `#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }` for `PSAwake.Tests.ps1`).
- **Strict Mode:** All executable scripts and modules MUST enable `Set-StrictMode -Version Latest`.
- **Error Preference:** Build and orchestration scripts MUST set `$ErrorActionPreference = 'Stop'`. Module functions MUST avoid mutating the caller's global `$ErrorActionPreference`.
- **Dual-Edition Parity (Desktop 5.1 + Core 7+):**
  - Do NOT use PowerShell 7-only syntax (no ternary `?:`, no null-coalescing `??` / `??=`, no pipeline chain operators `&&` / `||`).
  - Use `[System.Collections.Generic.List[T]]::new()` and `[System.Collections.Generic.Stack[T]]::new()` over `+=` array concatenation in loops.
  - Use `[System.Text.UTF8Encoding]::new($false)` / `($true)` with `[System.IO.File]::WriteAllText` for deterministic BOM control across both 5.1 and 7+.
  - Avoid `$IsWindows` (undefined in Windows PowerShell 5.1); use `$env:OS -eq 'Windows_NT'`.

---

## 2. File Encodings & Line Endings

Enforced by `.editorconfig`, `.gitattributes`, and `Invoke-Build.ps1 -FixEncoding`:

| File Pattern | Encoding (Repo) | Line Ending | Indentation |
|---|---|---|---|
| `*.ps1`, `*.psm1`, `*.psd1` | UTF-8 (no BOM) | CRLF (`\r\n`) | 4 spaces |
| `*.ps1xml` | UTF-8 (no BOM) | CRLF (`\r\n`) | 2 spaces |
| `*.yml`, `*.yaml` | UTF-8 (no BOM) | LF (`\n`) | 2 spaces |
| `*.md`, `LICENSE`, `.editorconfig`, `.gitattributes`, `.gitignore`, `.githooks/*` | UTF-8 (no BOM) | LF (`\n`) | 4 spaces (or natural prose) |
| Installed module files written by `Install-PSAwake.ps1` | **UTF-8 with BOM** (`EF BB BF`) | CRLF (`\r\n`) | 4 spaces / 2 spaces |

> **Why UTF-8 with BOM on installed files?** Windows PowerShell 5.1 defaults to the system ANSI code page when reading `.psm1`/`.psd1` files without a BOM. Embedding UTF-8 BOM hashes in `Install-PSAwake.ps1` guarantees clean parsing on all Windows 5.1 locales.

---

## 3. Formatting & Automated Enforcement

- **Formatter:** `Invoke-Formatter -ScriptDefinition ... -Settings .\PSScriptAnalyzerSettings.psd1`
- **Indentation:** 4 spaces (`Kind = 'space'`, `IndentationSize = 4`, `PipelineIndentation = 'IncreaseIndentationForFirstPipeline'`).
- **Whitespace:** Trim all trailing whitespace; end every file with a single final newline.
- **Pre-Commit Hook (`.githooks/pre-commit`):** Automatically runs `Invoke-Formatter` on staged `*.ps1`, `*.psm1`, and `*.psd1` files, preserves existing BOM state, and re-stages formatted files.
- **CI Format Check (`ci.yml`):** Runs a non-mutating `Invoke-Formatter` verification under `contents: read` permissions and fails the `lint` job if formatting drift is detected.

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

## 5. Cmdlet, Stream & Error-Handling Standards

1. **Function Signatures:**
   - Every function (public and private) MUST declare `[CmdletBinding()]` and `[OutputType(...)]`.
   - State-changing public functions (`Start-Awake`, `Invoke-WithAwake`) MUST declare `SupportsShouldProcess = $true` and guard side effects with `if ($PSCmdlet.ShouldProcess($target, $action))`.
   - Exported functions MUST include complete comment-based help (`.SYNOPSIS`, `.DESCRIPTION`, `.PARAMETER`, `.EXAMPLE`) placed at the `begin` of the function.
2. **Named Parameters Only:**
   - Always pass explicit parameter names and prefer `-LiteralPath` everywhere to avoid wildcard bracket issues.
3. **Stream Discipline:**
   - Emit status/lifecycle messages via `Write-Information` (Stream 6) through `Write-AwakeInfo` (in module) or `Write-GateBanner` (in `Invoke-Build.ps1`).
   - Never pollute Stream 1 (Success/Pipeline) with status text; reserve Stream 1 strictly for return values (`PSAwake.Status`, `[bool]`, workload output, `[System.IO.FileInfo]`, `PSAwake.BuildResult`).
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
  - Must parse cleanly via `[xml](Get-Content -LiteralPath ... -Raw)` with UTF-8 XML declaration.
  - All `ScriptProperty` and `ScriptBlock` formatters MUST use `[System.Globalization.CultureInfo]::InvariantCulture` for numeric/duration formatting.

---

## 7. Testing & Coverage Standards

- **Framework:** Pester 5.0+ (CI pins exact version `5.7.1`, `PSScriptAnalyzer` `1.23.0`).
- **Coverage Target:** `>= 85%` across `PSAwake.psm1`, `Build-PSAwakeInstaller.ps1`, and `Invoke-Build.ps1`.
- **Zero Side Effects:**
  - Tests MUST mock Win32 interop (`Initialize-AwakeInterop`, `Invoke-Win32SetExecutionState`, `Invoke-Win32GetSystemExecutionState`) so the host machine's power state is never altered.
  - File system tests MUST write exclusively inside Pester's `$TestDrive`.
  - Tests mutating thread culture (`CurrentCulture`/`CurrentUICulture`), `$ErrorActionPreference`, or loaded module state MUST restore them in `finally` or `AfterAll` blocks.
- **Deterministic Time:** Never use real `Start-Sleep` delays in tests; mock `Get-AwakeNow` and `Start-Sleep` to advance simulated clocks instantaneously.

---

## 8. Git, Versioning & Release Hygiene

- **Versioning:** Semantic Versioning (`X.Y.Z`), tagged as `vX.Y.Z` (or `vX.Y.Z-prerelease`). Tag core version MUST match `PSAwake.psd1` `ModuleVersion`.
- **Changelog:** Maintain `CHANGELOG.md` following *Keep a Changelog* (`## [X.Y.Z] - YYYY-MM-DD`) so `release.yml` can automatically extract release notes by regex.
- **Ignored Artifacts:** `dist/`, `test-results-*.xml`, `coverage-*.xml`, `testResults*.xml`, `.vscode/`, `Thumbs.db` are excluded via `.gitignore`.
