---
name: cut-release
description: Walk through cutting a PSAwake release, automating SemVer diff analysis, version/changelog/docs boilerplate updates, verification gates, commit message generation, PR template population, and tag/rehearsal handoff. Use when preparing a vX.Y.Z release. Do not use for routine code edits without commit or release preparation (use governance-process).
---

# Guided Release Orchestration & Commit Authoring

Guide the maintainer step-by-step through analyzing repository changes, updating all release boilerplate, verifying build gates, generating commit messages, populating the PR template, and rehearsing/tagging a GitHub Release per [docs/governance/release-process.md](../../../docs/governance/release-process.md).

For routine commit prose use [draft-commit](../draft-commit/SKILL.md). In this skill, hand off Git/GitHub writes to the maintainer. If called from an approved [contributor-workflow through-tag plan](../contributor-workflow/SKILL.md#through-tag-opt-in), return the version and validation inputs to that workflow; this skill does not execute its writes or request duplicate approvals for actions already in its approved plan.

## Phase 1: Diff Analysis & SemVer Triage (Checkpoint 1)

1. **Inspect changes since the previous release tag:**
   ```cmd
   git status -s
   git describe --tags --abbrev=0
   git log <last-tag>..HEAD --oneline
   git diff --stat <last-tag>..HEAD
   ```
2. **Recommend the next SemVer version (`MAJOR.MINOR.PATCH`):**
   - **MAJOR (`X.0.0`):** Breaking changes to exported cmdlet parameters, `FullyQualifiedErrorId` values, output types, or minimum PowerShell version.
   - **MINOR (`X.Y.0`):** Backwards-compatible cmdlets, parameters/switches, ETS properties, or packaging capabilities.
   - **PATCH (`X.Y.Z`):** Backwards-compatible bug fixes, security hardening, or documentation/help updates.
3. **Checkpoint 1 — Confirm with the user before editing version files:**
   - Present the categorized change summary, recommended version `X.Y.Z` (or prerelease `X.Y.Z-rc.N`), and release date (`YYYY-MM-DD`).
   - Ask whether `AGENTS.md` version text should also bump (requires updating `PSAwake.psm1` embedded templates in lockstep; usually skipped on patch releases).

## Phase 2: Automated Boilerplate & Documentation Sweep

Once the target version and date are approved, apply all boilerplate updates:

1. **Module Manifest (`PSAwake.psd1`):**
   - Set `ModuleVersion = 'X.Y.Z'`.
   - Update `PrivateData.PSData.ReleaseNotes` with a concise `vX.Y.Z` summary.
2. **Changelog ([CHANGELOG.md](../../../CHANGELOG.md)):**
   - Move entries under `## [Unreleased]` into `## [X.Y.Z] - YYYY-MM-DD` using Keep a Changelog categories (`Added`, `Changed`, `Fixed`, `Security`, `Removed`). Stable tag builds reject `TBD`, undated, or empty sections.
   - Update bottom reference links so `[Unreleased]` compares `vX.Y.Z...HEAD` and `[X.Y.Z]` compares `vPrev...vX.Y.Z`.
3. **Security Policy & Version Headers (for Minor/Major or contract changes):**
   - Update the Supported Versions table in [SECURITY.md](../../../SECURITY.md).
   - Treat `PSAwake.psd1` as the module version authority. Update feature-introduction notes when applicable; do not add current-version banners to revision-scoped docs.
   - **Export template parity:** If the checked-in `AGENTS.md` or keep-alive guidance changes, update the matching text in `Get-AwakeAgentSkillTemplate` in `PSAwake.psm1`. Verify exports in a disposable workspace; the exporter adds its own markers.
4. **Documentation Coherency Pass:**
   - Execute [docs-coherency](../docs-coherency/SKILL.md) to verify cmdlet help in `PSAwake.psm1`, `en-US/about_PSAwake.help.txt`, and `PACKAGE-README.md`.

## Phase 3: Full Local Verification Gates

Run the verification suite per [governance-process](../governance-process/SKILL.md) (wrap multi-minute runs in `iawake` per [keep-alive](../keep-alive/SKILL.md)):

1. **Encoding, formatting, analyzer, Pester (`>= 85%` coverage), and offline installer:**
   ```powershell
   .\Invoke-Build.ps1 -FixEncoding -Format -Coverage -ShowMissed -Verbosity Normal
   ```
   Verify on both **PowerShell 7+ (`pwsh`)** and **Windows PowerShell 5.1 (`powershell`)**.
2. **Installer preview & release acceptance tests:**
   ```powershell
   .\dist\Install-PSAwake.ps1 -AddPromptBadge -WhatIf
   ```
   When `Build-PSAwakeInstaller.ps1` or installer logic changed, also run the [installer acceptance container](../../../docs/governance/repository-tools.md#run-installer-acceptance-locally) against the exact offline installer.
3. **Native `Get-Help` & Markdown link validation:**
   - Import `.\PSAwake.psd1 -Force` and verify `Get-Help` for `about_PSAwake`, `Start-Awake`, `Invoke-WithAwake`, `Get-AwakeStatus`, and `Export-AwakeAgentSkills`.
   - Normalize UTF-8 (no BOM) + LF on any edited `.agents/**/*.md` files, stage changes, run `pwsh -NoProfile -File .\tools\Test-PSAwakeStagedFormatting.ps1`, and run `python tools/psawake_check_docs_links.py`.

## Phase 4: Commit Message Generation & Release PR (Checkpoint 2)

### 4.1 Draft the Release Commit Message

Use [draft-commit](../draft-commit/SKILL.md) against the reviewed staged changes (for example, `Prepare PSAwake vX.Y.Z release`).

### 4.2 Populate Pull Request Template
Follow [draft-pr](../draft-pr/SKILL.md) to fill out [.github/pull_request_template.md](../../../.github/pull_request_template.md) (`## Summary`, `## Related Issue`, and `## Checklist`—checking `[x]` **only** for gates and PowerShell editions actually executed).

**Checkpoint 2:** Present the proposed commit message and PR description to the user and hand them to the maintainer to review, commit, and push manually or through the [optional contributor helper](../../../docs/governance/contributor-workflow.md).

## Phase 5: Rehearsal, Manual Checks & Tag Handoff (Checkpoint 3)

By default, hand off `v*` tag creation and push to the maintainer. Only the [contributor-workflow through-tag opt-in](../contributor-workflow/SKILL.md#through-tag-opt-in) can execute these actions under an approved plan. Keep the release environment approval with the maintainer in either mode. Walk the user through the final release gates:

1. **CI and security review:** Confirm that post-merge CI and the required security gate passed on the release SHA. Review Pinact minimum age as advisory.
2. **Required human-interactive checks:**
   - Test `.\dist\Install-PSAwake.ps1 -Confirm` interactively in a disposable `-DocumentsRoot` on both `pwsh` and `powershell`.
   - If wake-lock, session-lock, or process-binding code changed, prompt the maintainer to run the [interactive Windows wake lifecycle check](../../../docs/verification/test-strategy.md#interactive-windows-wake-lifecycle-check).
3. **Non-publishing GitHub Actions rehearsal when required or chosen:**
   - Guide the maintainer through [rehearse-without-publishing](../../../docs/governance/release-process.md#rehearse-without-publishing) (**Actions → PSAwake Release → Run workflow** with e.g. `vX.Y.Z-rc.1`) to verify the security gate, `build`, and both Windows `verify` legs on the intended commit before tagging. For a routine release, record the reason if the maintainer omits the rehearsal; keep the tag verification and human checks. The optional contributor helper can dispatch and inspect rehearsals; it does not authorize or create tags.
4. **Annotated tag & post-publish verification (after PR merges to `main`):**
   ```powershell
   git checkout main
   git pull --ff-only
   git tag -a vX.Y.Z -m "Release vX.Y.Z"
   git push origin vX.Y.Z
   ```
   Remind the maintainer to verify the `release` environment reviewer and tag rules before pushing, then review and approve the deployment in GitHub Actions and verify the published release via `.\Install-PSAwakeVerified.ps1 -Tag vX.Y.Z -VerifyOnly`.
