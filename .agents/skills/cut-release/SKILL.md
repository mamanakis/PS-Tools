---
name: cut-release
description: Walk through cutting a PSAwake release, automating SemVer diff analysis, version/changelog/docs boilerplate updates, verification gates, commit message generation, PR template population, and tag/rehearsal handoff. Use when preparing a vX.Y.Z release or generating commit messages from staged/branch changes. Do not use for routine code edits without commit or release preparation (use governance-process).
---

# Guided Release Orchestration & Commit Authoring

Guide the maintainer step-by-step through analyzing repository changes, updating all release boilerplate, verifying build gates, generating commit messages, populating the PR template, and rehearsing/tagging a GitHub Release per [docs/governance/release-process.md](../../../docs/governance/release-process.md).

*(If invoked solely to generate a commit message for non-release work, jump directly to **Phase 4.1**.)*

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
   - Synchronize version callouts across `docs/README.md`, `docs/requirements/srs.md`, `docs/requirements/behavioral-spec.md`, `docs/architecture/system-architecture.md`, `docs/operations/user-guide.md`, and `.agents/skills/psawake-agent/SKILL.md`.
   - **Protected Export Template Rule:** Never edit `(vX.Y.Z)` in `AGENTS.md` or `.agents/skills/keep-alive/SKILL.md` in isolation. If updating `AGENTS.md`, update `Get-AwakeAgentSkillTemplate` in `PSAwake.psm1` first and run `.\Export-AwakeAgentSkills.ps1 -Force` so SHA-256 export markers stay valid.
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
   When `Build-PSAwakeInstaller.ps1` or installer logic changed, also execute `tools/PSAwake.Release.Tests.ps1` against `.\dist\Install-PSAwake.ps1`.
3. **Native `Get-Help` & Markdown link validation:**
   - Import `.\PSAwake.psd1 -Force` and verify `Get-Help` for `about_PSAwake`, `Start-Awake`, `Invoke-WithAwake`, `Get-AwakeStatus`, and `Export-AwakeAgentSkills`.
   - Normalize UTF-8 (no BOM) + LF on any edited `.agents/**/*.md` files, stage changes, run `pwsh -NoProfile -File .\tools\Test-StagedFormatting.ps1`, and run `python tools/check_docs_links.py`.

## Phase 4: Commit Message Generation & Release PR (Checkpoint 2)

### 4.1 Generate Commit Message (Standalone or Release)
1. Inspect `git diff --staged` (or working tree diff if unstaged) and `git log -n 10 --oneline` to match repository conventions.
2. Draft a clean, reviewable commit message:
   - **Subject line (<= 72 chars):** Imperative mood naming the concrete outcome (e.g., `Prepare PSAwake v2.6.0 release` or `Fix lock-aware display restore on session unlock`).
   - **Body:** 2–5 concise bullets summarizing *what* changed and *why*, grouped logically (runtime/cmdlet behavior, docs/release metadata, tests/gates verified). Never include raw secrets, local machine paths, or unexecuted test claims.

### 4.2 Populate Pull Request Template
Follow [draft-pr](../draft-pr/SKILL.md) to fill out [.github/pull_request_template.md](../../../.github/pull_request_template.md) (`## Summary`, `## Related Issue`, and `## Checklist`—checking `[x]` **only** for gates and PowerShell editions actually executed).

**Checkpoint 2:** Present the proposed commit message and PR description to the user and wait for approval before running `git commit` or pushing a branch.

## Phase 5: Rehearsal, Manual Checks & Tag Handoff (Checkpoint 3)

Never auto-push a `v*` release tag without explicit maintainer execution. Walk the user through the final release gates:

1. **Advisory workflow review:** Confirm recent Actions runs for Trivy (`trivy.yaml`), zizmor (`zizmor.yml`), and Pinact (`pinact.yml`), plus the 14-day Dependabot cooldown status.
2. **Required human-interactive checks:**
   - Test `.\dist\Install-PSAwake.ps1 -Confirm` interactively in a disposable `-DocumentsRoot` on both `pwsh` and `powershell`.
   - If wake-lock, session-lock, or process-binding code changed, prompt the maintainer to run the [interactive Windows wake lifecycle check](../../../docs/verification/test-strategy.md#interactive-windows-wake-lifecycle-check).
3. **Non-publishing GitHub Actions rehearsal:**
   - Guide the maintainer through [rehearse-without-publishing](../../../docs/governance/release-process.md#rehearse-without-publishing) (**Actions → PSAwake Release → Run workflow** with e.g. `vX.Y.Z-rc.1`) to verify `build` and both Windows `verify` legs before tagging.
4. **Annotated tag & post-publish verification (after PR merges to `main`):**
   ```powershell
   git checkout main
   git pull --ff-only
   git tag -a vX.Y.Z -m "Release vX.Y.Z"
   git push origin vX.Y.Z
   ```
   Remind the maintainer to approve the `release` environment deployment in GitHub Actions and verify the published release via `.\Install-PSAwakeVerified.ps1 -Tag vX.Y.Z -VerifyOnly`.
