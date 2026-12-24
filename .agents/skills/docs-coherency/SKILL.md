---
name: docs-coherency
description: Audit and synchronize PSAwake documentation, comment-based help, conceptual help, changelogs, release ZIP readme, agent export templates, and Markdown links. Use after changing cmdlets, parameters, aliases, defaults, architecture, or docs, or before opening a PR or release. Do not use for running PowerShell code/Pester gates alone (use governance-process).
---

# Documentation Consistency & Coherency Pass

Synchronize user-facing and engineering documentation across every PSAwake layer so native help, specs, release package docs, and links never drift.

## Entry Points & Audit Matrix

Verify that cmdlet names, aliases, parameters, default values, error IDs, version numbers, and behavioral claims agree across all affected layers:

- **Module & Native Help:** `PSAwake.psd1` (`ModuleVersion`, `FunctionsToExport`, `AliasesToExport`, `ReleaseNotes`), `PSAwake.psm1` (comment-based help), and `en-US/about_PSAwake.help.txt` (~80-column wrap).
- **Agent Export Templates:** Keep the checked-in `AGENTS.md` and keep-alive skill text in sync with their templates in `PSAwake.psm1` (`Get-AwakeAgentSkillTemplate`). The exporter also owns the generated `CLAUDE.md`. Check wrapper help only when the wrapper contract changes; verify generated content in a disposable workspace.
- **Root & Release Package Overviews:** `README.md`, `PACKAGE-README.md` (release module ZIP template using `__PSAWAKE_PACKAGE_VERSION__` and `__PSAWAKE_SOURCE_REF__`—local links must resolve inside the packaged module folder), `SUPPORT.md`, `SECURITY.md`, and `CONTRIBUTING.md`.
- **Engineering Docs (`docs/`):**
  - Indexes: `docs/README.md` is the canonical repository file map; `docs/architecture/adr/README.md` indexes architecture decisions. Link to them rather than copying file inventories.
  - Operations: `docs/operations/user-guide.md`, `docs/operations/installation-and-deployment.md`, `docs/operations/troubleshooting.md`
  - Architecture: `docs/architecture/system-architecture.md`, `docs/architecture/detailed-design.md`, and `docs/architecture/adr/ADR-*.md`
  - Requirements & Verification: `docs/requirements/srs.md`, `docs/requirements/behavioral-spec.md`, `docs/verification/test-strategy.md`, and `docs/verification/traceability-matrix.md`
  - Governance: `docs/governance/coding-standards.md` and `docs/governance/release-process.md`

## Safe Verification

1. **Validate tracked Markdown links and heading anchors:**
   ```cmd
   python tools/psawake_check_docs_links.py
   ```
   `tools/psawake_check_docs_links.py` inspects `git ls-files`, so stage newly created `.md` files (`git add <file>`) before running it. For staged or extracted release ZIP directories, also run `python tools/psawake_check_docs_links.py --package-root <dir>`.
2. **Verify native `Get-Help` rendering** when help text or parameters changed:
   ```powershell
   Import-Module .\PSAwake.psd1 -Force
   Get-Help about_PSAwake
   Get-Help Start-Awake -Full
   Get-Help Invoke-WithAwake -Full
   Get-Help Get-AwakeStatus -Full
   Get-Help Export-AwakeAgentSkills -Full
   ```
3. **Check `CHANGELOG.md` and file encodings:**
   - Record user-visible changes under `## [Unreleased]` in `CHANGELOG.md` following Keep a Changelog.
   - Ensure all `.md` files and `en-US/about_PSAwake.help.txt` use **UTF-8 (no BOM)** with **LF** line endings.
   - Run `.\Invoke-Build.ps1 -FixEncoding` for root/`.github`/`docs`/`en-US` targets, and explicitly verify UTF-8 (no BOM) + LF on `.agents/**/*.md`, `AGENTS.md`, and `PACKAGE-README.md` (which `-FixEncoding` does not rewrite).

## Pitfalls & Guardrails

- **No stale examples or requirement IDs:** If a parameter, alias, or `FullyQualifiedErrorId` changes, update every example and requirement/test mapping across `srs.md`, `behavioral-spec.md`, and `traceability-matrix.md`.
- **Keep indexes complete:** Every new document or ADR under `docs/` must be linked in `docs/README.md` (and `docs/architecture/adr/README.md` for ADRs).
- **Do not hand-edit `.agents/skills/keep-alive/SKILL.md` in isolation:** `Export-AwakeAgentSkills -Clean` validates path-bound SHA-256 markers generated from `PSAwake.psm1`.
