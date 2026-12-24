---
name: draft-issue
description: Draft structured GitHub bug reports and feature requests conforming to PSAwake issue templates and triage rules. Use when reporting defects, Win32 state-merging bugs, installer/build issues, or proposing enhancements. Do not use for security vulnerabilities (use SECURITY.md private advisories) or Pull Request descriptions (use draft-pr).
---

# Drafting GitHub Issues

Write focused, reproducible GitHub issues aligned with `.github/ISSUE_TEMPLATE/bug_report.md`, `.github/ISSUE_TEMPLATE/feature_request.md`, and `.github/ISSUE_TEMPLATE/config.yml`.

## Pre-Draft Triage

1. **Security stop-gate:** Never draft a public issue for a vulnerability or suspected secret. Route security findings privately via `SECURITY.md` (`https://github.com/mamanakis/PS-Tools/security/advisories/new`).
2. **Operational boundaries vs. bugs:** Check `docs/operations/troubleshooting.md` and `SUPPORT.md` first—GPO inactivity lock screens, hardware lid-close or critical-battery sleep, detached GUI launcher exits without `Start-Process -Wait`, or non-Windows `PlatformNotSupported` errors are documented boundaries (`ADR-001`), not module defects.
3. **Duplicate & design check:** Search existing issues before opening a bug report, and open a feature request to align on design before implementing larger or architectural changes (`CONTRIBUTING.md`).

## Option A: Bug Report (`.github/ISSUE_TEMPLATE/bug_report.md`)

- **Title:** `[Bug]: <specific broken behavior and trigger>` (label: `bug`)
- **`## Description`:** Concise summary of the defect and affected command/script (`Start-Awake`, `Invoke-WithAwake`, `Get-AwakeStatus`, `Export-AwakeAgentSkills`, `Install-PSAwake.ps1`, or `Invoke-Build.ps1`).
- **`## Steps to Reproduce`:** Minimal, numbered PowerShell commands from a clean session.
- **`## Expected vs. Actual Behavior`:**
  - `- **Expected:**` Concrete expected state, output, or Win32 execution flag behavior.
  - `- **Actual:**` Observed output, exception/`FullyQualifiedErrorId`, or premature sleep behavior.
- **`## Environment`:**
  - **Windows Version:** (e.g., Windows 11 24H2 / Windows Server 2025)
  - **PowerShell Version:** output of `$PSVersionTable.PSVersion` (and `$PSVersionTable.PSEdition`: `Desktop` 5.1 vs. `Core` 7+)
  - **PSAwake Version:** output of `(Get-Module PSAwake -ListAvailable).Version`
- **`## Additional Context`:** Sanitized `Get-AwakeStatus | Format-List`, elevated `powercfg /requests` (if sleep-related), or error record details.

## Option B: Feature Request (`.github/ISSUE_TEMPLATE/feature_request.md`)

- **Title:** `[Feature]: <concise user-facing capability>` (label: `enhancement`)
- **`## Problem / Use Case`:** Concrete workflow pain point or scenario not solved by current cmdlets.
- **`## Proposed Solution`:** Desired cmdlet/parameter UX, pipeline/stream behavior, and compatibility across **Windows PowerShell 5.1** and **PowerShell 7+** with zero external runtime dependencies. Note if protected internals (`ADR-001`..`ADR-004`, Win32 P/Invoke, `$script:AwakeStacks`, `.ps1xml` views) would be affected.
- **`## Alternatives Considered`:** Existing workarounds (such as `-ProcessId`, `-AllowDisplayOffWhileLocked`, or `Start-Process -Wait`) or rejected designs (e.g., why synthetic `SendKeys` / mouse jigglers are excluded per `ADR-001`).

## Pitfalls & Sanitization

- **Never fabricate diagnostics:** Only include `$PSVersionTable`, `Get-AwakeStatus`, or error output that was actually observed; leave clear placeholders when the reporter must supply values.
- **Redact sensitive data:** Strip local usernames, workstation paths, tokens, and raw scriptblocks/passwords (`AGENTS.md` rule) from pasted logs.

Return an editable issue draft for human review. Do not open, update, close, or comment on an issue as part of drafting.
