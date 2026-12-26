---
name: psawake-agent
description: Route contributor, maintainer, and AI agent workflows across PSAwake repository skills (guided releases, commit messages, governance gates, documentation coherency, PR descriptions, issue drafting, and keep-alive execution). Use when starting work in PSAwake or deciding which .agents skill and repository source of truth applies.
---

# PSAwake Repository Agent Router

`PSAwake` is a Windows PowerShell module that uses Win32 requests to defer idle sleep and display timeout. See [support and verification scope](../../../docs/README.md#support-and-verification-scope) for runtime, contributor builds, and tested configurations.

- **Authoritative rules:** `AGENTS.md`, `CONTRIBUTING.md`, `PSAwake.BuildSettings.psd1`, and `PSScriptAnalyzerSettings.psd1`.
- **Source map:** See the [repository file map](../../../docs/README.md#documentation-and-repository-support-files) for file roles and authoritative configuration.

## Skill Routing

| User intent | Skill | Use when | Do not use when |
| --- | --- | --- | --- |
| Issue-to-PR and release checkpoints | [contributor-workflow](../contributor-workflow/SKILL.md) | Coordinating issue, commit, PR, and rehearsal with explicit approvals; merging and tagging only in the maintainer-approved `--through-tag` mode | Standalone drafting, deployment approval, or direct publication |
| Guided release | [cut-release](../cut-release/SKILL.md) | Cutting a `vX.Y.Z` release, updating version/changelog boilerplate, or rehearsing a release | Making routine code edits without commit or release prep |
| Staged commit prose | [draft-commit](../draft-commit/SKILL.md) | Drafting a reviewed message from the staged index | Staging, committing, or pushing |
| GitHub CLI reference | [gh-reference](../gh-reference/SKILL.md) | Read-only GitHub inspection for drafting or status | Remote changes or authorizing actions |
| Code, test & local build gates | [governance-process](../governance-process/SKILL.md) | Editing `.ps1`/`.psm1`/`.psd1`/`.ps1xml` or running `Invoke-Build.ps1` quality gates | Drafting standalone GitHub issues or PR text only |
| Docs, help & link synchronization | [docs-coherency](../docs-coherency/SKILL.md) | Updating cmdlets/parameters, root/package docs, `docs/`, conceptual help, or changelog entries | Running code-only changes with no doc/help surface |
| Pull Request titles & bodies | [draft-pr](../draft-pr/SKILL.md) | Opening or revising a PR against `.github/pull_request_template.md` | Reporting bugs or proposing unimplemented features |
| Bug reports & feature requests | [draft-issue](../draft-issue/SKILL.md) | Formatting issues with `.github/ISSUE_TEMPLATE/` and environment diagnostics | Reporting security vulnerabilities (use private advisories) |
| Preventing host sleep on long runs | [keep-alive](../keep-alive/SKILL.md) | Wrapping multi-minute `Invoke-Build.ps1` or verification runs in `Invoke-WithAwake` (`iawake`) | Modifying `PSAwake` internals or governance files |

## Cross-Cutting Rules

- **Dual-engine & Windows-only:** Maintain 100% parity across Windows PowerShell 5.1 (`Desktop`) and PowerShell 7+ (`Core`); use `$env:OS -eq 'Windows_NT'` and avoid PS 7-only operators (`?:`, `??`, `&&`, `||`).
- **Encoding discipline:** UTF-8 (no BOM) + **CRLF** for `.ps1`, `.psm1`, `.psd1`, `.ps1xml`; UTF-8 (no BOM) + **LF** for `.md`, `.yml`/`.yaml`, `en-US/*.help.txt`, and dotfiles.
- **Protected files:** Ask before changing Win32 state-merging, `$script:AwakeStacks`, P/Invoke signatures, or `.ps1xml` views, and keep `.agents/skills/keep-alive/SKILL.md` aligned with `Export-AwakeAgentSkills` in `PSAwake.psm1`.
