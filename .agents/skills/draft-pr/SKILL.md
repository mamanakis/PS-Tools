---
name: draft-pr
description: Write or revise a PSAwake Pull Request title and body aligned with .github/pull_request_template.md, CONTRIBUTING.md, and CHANGELOG.md. Use when opening a PR, updating a PR description after review feedback, or summarizing branch changes for maintainer review. Do not use for drafting bug reports or feature requests (use draft-issue).
---

# Writing PR Titles and Descriptions

Write PR titles and descriptions for a PSAwake user or single-maintainer reviewer who has not read the conversation or raw diff.

## Writing Principles

- **Describe the final result:** Compare the title and body against the full current diff (`git diff main...HEAD`), using the intended PR base (normally `main`), especially after review feedback changes the implementation. Remove abandoned approaches, stale claims, and intermediate debugging notes.
- **Lead with the user-visible outcome:** Name the affected cmdlet/workflow and outcome in the title (e.g., `Add -ProcessId lifetime binding to Start-Awake`, not `Address review feedback` or `Fix CI`). For internal build, test, or agent-skill changes, state the concrete contributor/maintainer benefit without inventing user-facing impact.
- **Make behavior concrete:** For new parameters or commands, include a short, valid PowerShell snippet and its expected result. For bug fixes, explain the trigger and before/after behavior in plain text so readers understand the change without opening external links.
- **Keep scope focused:** Per `CONTRIBUTING.md`, PRs should stay small and scoped to a single fix or feature.

## Workflow

### 1. Inspect the Complete Branch Diff
```cmd
git status -s
git log main..HEAD --oneline
git diff --stat main...HEAD
```
Also inspect staged/unstaged changes (`git diff` and `git diff --staged`) if commits have not been created yet.

### 2. Draft Title & Populate `.github/pull_request_template.md`

Use the exact sections from `.github/pull_request_template.md`:

#### `## Summary`
- Explain **what** changed and **why** in 2–4 concise bullets or a short paragraph, opening with the problem/use case and resulting behavior.
- Explicitly call out any protected-area changes (`ADR-001`..`ADR-004`, Win32 P/Invoke signatures, `$script:AwakeStacks`, `PSAwake.Types.ps1xml` / `PSAwake.Format.ps1xml`, or offline installer staging).
- Include a brief PowerShell input/output example when CLI behavior or formatting changed.

#### `## Related Issue`
- Evaluate the full branch diff (`git diff main...HEAD`) against any linked issue before drafting. Use `Closes #<issue-number>` or `Resolves #<issue-number>` when the PR fully resolves the issue (repeating the keyword for each issue, e.g., `Closes #13, Closes #14`), `Refs #<issue-number>` for partial/related work, or `N/A` when no issue exists (including release-prep PRs).

#### `## Verification`
- Name the requirement ID or changed behavior. Give a run/job link or local command, edition if applicable, and result. List untested scope explicitly; label reused results and link the original run.

#### `## Checklist`
Mark `[x]` **only** for gates and PowerShell editions actually executed and verified on the final diff:
- `- [ ] Ran .\Invoke-Build.ps1 locally and all gates passed`
- `- [ ] Tested on Windows PowerShell 5.1 and/or PowerShell 7+`
- `- [ ] Added or updated tests under `tests/` (if applicable)`
- `- [ ] Updated documentation (docs/, README.md, en-US/about_PSAwake.help.txt, comment-based help) and CHANGELOG.md (if applicable)`

## Guardrails

- **Never fabricate validation:** Do not claim `5.1` or `7+` testing, coverage numbers, interactive Windows wake-lifecycle checks, or `Invoke-Build.ps1` passes that were not run; state which edition(s) and flags were actually executed.
- **Align with `CHANGELOG.md` and advisory checks:** User-visible changes in `## Summary` must match `## [Unreleased]` in `CHANGELOG.md`. When GitHub Actions or packaging files change, note any relevant Trivy, zizmor, or Pinact checks (`CONTRIBUTING.md`).

Return reviewed draft text only. The optional [contributor helper](../../../docs/governance/contributor-workflow.md) takes just the title and summary; it leaves checklist items unchecked and requires an explicit issue number and relationship. Do not create or update a PR as part of drafting.
