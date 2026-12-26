# ADR-003: Single-Quoted Payload Packaging, Scope Isolation & Transactional Staging

- **Status:** Accepted
- **Related Requirements:** `FR-09`, `NFR-02`, `NFR-03`, `NFR-04`

---

## Context

`PSAwake` targets both internet-connected workstations (verified release downloads), enterprise `AllSigned` endpoints, and air-gapped Windows environments where PowerShell Gallery (`Install-Module`) is unavailable or restricted. Packaging a multi-file PowerShell module into a single self-contained `.ps1` installer introduces four engineering hazards:

1. **Here-String Collisions:** `PSAwake.psm1` contains inline C# inside `@' ... '@` here-strings at column 0, which breaks outer `@' ... '@` embedding in a generated script.
2. **Windows PowerShell 5.1 Encoding Defaults:** Windows PowerShell 5.1 reads BOM-less files using the legacy system ANSI code page, risking character corruption on non-UTF-8 locales.
3. **Dot-Sourcing / `iex` Variable Leakage:** Running an installer via `irm ... | iex` executes in the caller's scope and can leak internal variables or overwrite `$ErrorActionPreference`.
4. **Partial Writes on Interrupted Upgrades:** Writing directly over an installed module directory can leave a broken module if hash verification or disk I/O fails mid-upgrade.

---

## Decision

1. **Single-Quoted Escaped Payloads + AST Verification:** `Build-PSAwakeInstaller.ps1` normalizes all 5 runtime/help files to CRLF, computes UTF-8-with-BOM SHA-256 digests, doubles straight and typographic single quotation marks inside single-quoted literals, and validates the compiled script with `[System.Management.Automation.Language.Parser]::ParseInput`.
2. **UTF-8 with BOM on the Installer and Installed Files:** The builder writes `Install-PSAwake.ps1` with a UTF-8 BOM (`EF BB BF`) so Desktop 5.1 decodes the outer script correctly. The installer writes module payloads with the same encoding and verifies on-disk SHA-256 checksums against embedded hashes.
3. **Isolated Call-Operator Scope:** The generated installer wraps its body in `& { param(...) ... }`, forwarding `$PSCmdlet` and `[bool]$WhatIfPreference` so `-WhatIf` works while keeping caller scope clean.
4. **Transactional Staging & `-NoImport`:** Installs stage into `.staging-<version>-<guid>`, run SHA-256 + `Test-ModuleManifest` checks, and activate using same-parent directory renames with `.backup-*` rollback on error. If rollback also fails, the installer reports both errors and the backup path. `-NoImport` skips `Import-Module`, not manifest validation or execution policy; use the verified ZIP for signing under `AllSigned`.

---

## Consequences

- **Positive:** Zero external tooling (`7z`, `NuGet`, `PowerShellGet`) needed on air-gapped targets, immune to nested here-string syntax breaks, isolates installer variables from the caller, and supports transactional staging.
- **Trade-off:** Repository source files remain UTF-8 *without* BOM (per `.editorconfig`), while the generated installer and installed module files use UTF-8 *with* BOM for Desktop 5.1 compatibility.
