# PSAwake Source Inventory & Feature Map

Summary of authoritative paths in the `PSAwake` repository.

| Area | Repository Paths | Role |
| --- | --- | --- |
| Core module & CLI | `PSAwake.psd1`, `PSAwake.psm1`, `PSAwake.ps1` | Module metadata, Win32 P/Invoke interop, per-thread lock stack, public cmdlets, CLI entrypoint |
| ETS types & formatting | `PSAwake.Types.ps1xml`, `PSAwake.Format.ps1xml` | Computed properties and table/list views (`ADR-004`) |
| Agent skill export | `PSAwake.psm1` (`Export-AwakeAgentSkills`), `Export-AwakeAgentSkills.ps1`, `AGENTS.md`, `.agents/skills/keep-alive/SKILL.md` | Embedded templates and wrapper script for workspace AI bootstrapping |
| Repository AI skills | `.agents/skills/psawake-agent/`, `.agents/skills/cut-release/`, `.agents/skills/governance-process/`, `.agents/skills/docs-coherency/`, `.agents/skills/draft-pr/`, `.agents/skills/draft-issue/`, `.agents/skills/draft-commit/`, `.agents/skills/gh-reference/` | Contributor/maintainer workflow router, guided release & commit authoring, quality gates, doc coherency, PRs, and issues |
| Build, lint & staged checks | `Invoke-Build.ps1`, `PSAwake.BuildSettings.psd1`, `PSScriptAnalyzerSettings.psd1`, `tools/Test-PSAwakeStagedFormatting.ps1`, `.githooks/pre-commit` | 4-gate local orchestrator, pinned tool/coverage policy, 46-rule analyzer settings, index-only format check |
| Optional contributor tooling | `tools/Invoke-PSAwakeWorkflow.ps1`, `tools/Invoke-PSAwakeWorkflowGuide.ps1`, `tools/psawake_ci_evidence.py` | Reviewed Git/GitHub conveniences; CI evidence lookup and recording |
| Packaging & verified install | `Build-PSAwakeInstaller.ps1`, `Install-PSAwakeVerified.ps1` | Single-quoted offline installer compiler (`ADR-003`) and Cosign-verified release bootstrapper |
| Automated verification | `PSAwake.Tests.ps1`, `tools/PSAwake.Installer.Tests.ps1`, `tools/psawake_check_docs_links.py`, `tools/psawake_check_workflows.py`, `tools/test_psawake_tools.py` | Pester suite, exact installer acceptance, Markdown and workflow checkers, and offline tool fixtures |
| Native & package docs | `en-US/about_PSAwake.help.txt`, `README.md`, `PACKAGE-README.md`, `CHANGELOG.md` | Conceptual `Get-Help` topic, repo overview, release module ZIP readme template, Keep a Changelog history |
| Engineering & governance docs | `docs/README.md`, `docs/requirements/`, `docs/architecture/`, `docs/verification/`, `docs/operations/`, `docs/governance/` | V-model SRS, behavioral spec, ADRs `001`–`004`, RTM, user/deployment/troubleshooting guides, coding & release standards |
| Community & automation | `CONTRIBUTING.md`, `SECURITY.md`, `SUPPORT.md`, `.github/pull_request_template.md`, `.github/ISSUE_TEMPLATE/`, `.github/workflows/` | PR/issue templates, private vulnerability reporting, CI/release and advisory workflows (Trivy, zizmor, Pinact) |
