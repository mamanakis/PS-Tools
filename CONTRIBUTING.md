# Contributing to PSAwake

Thank you for your interest in contributing to `PSAwake`! This repository is maintained by a single maintainer, so please keep pull requests focused and allow some time for review.

## Before You Start

- **Bugs:** Check [existing issues](https://github.com/mamanakis/PS-Tools/issues) before opening a new bug report.
- **Features & Larger Changes:** Open a feature request issue first to discuss the design before spending time on an implementation.
- **Security Issues:** Follow [SECURITY.md](SECURITY.md) and report privately via GitHub Security Advisories.

## Development Prerequisites

- Windows with **Windows PowerShell 5.1** or **PowerShell 7.4+** for the pinned Pester 6 build gates. This is a contributor-tool requirement, not a new minimum for the PSAwake module; see [Support and verification scope](docs/README.md#support-and-verification-scope).
- **Python 3.10+** on `PATH` for the Python checks and staged workflow checks; Git for index-based tooling.
- [PSScriptAnalyzer](https://www.powershellgallery.com/packages/PSScriptAnalyzer) and [Pester](https://www.powershellgallery.com/packages/Pester) at the versions pinned in [`PSAwake.BuildSettings.psd1`](PSAwake.BuildSettings.psd1), which also defines the shared coverage floor.

Install required modules if needed:

```powershell
.\Invoke-Build.ps1 -InstallTools -CheckFormat -Coverage
```

## Local Validation

Run the local build script before opening a pull request. To enable the optional staged-format check, run `git config core.hooksPath .githooks` and ensure PowerShell 7 (`pwsh`) is on `PATH`. The hook validates staged PowerShell formatting and workflow expressions without changing the index or worktree. If it finds formatting drift, run the formatter, review the diff, and stage only the intended changes. See [Repository Tools](docs/governance/repository-tools.md) for the hook, Python checks, workflow helper, and release tests.

```powershell
# Auto-format indentation/whitespace and run all 4 quality gates
.\Invoke-Build.ps1 -Format

# Verify code coverage against the shared policy (85% by default)
.\Invoke-Build.ps1 -Coverage -ShowMissed
```

Run the CI companion checks for tooling, documentation, or workflow changes:

```powershell
python tools/psawake_check_docs_links.py
python tools/psawake_check_workflows.py
python -B -m unittest discover -s tests/python
```

All four build gates must pass:

1. **Manifest Validation and XML Well-Formedness** (`PSAwake.psd1`, `.Types.ps1xml`, `.Format.ps1xml`)
2. **PSScriptAnalyzer** (strict rules in `PSScriptAnalyzerSettings.psd1`, 0 warnings)
3. **Pester Test Suites** (explicit `TestTargets` in `PSAwake.BuildSettings.psd1`)
4. **Offline Installer Build** (`Build-PSAwakeInstaller.ps1`)

## Advisory GitHub Checks

Review Trivy, zizmor, and Pinact results in Actions when relevant to your pull request. They are advisory checks, not substitutes for the local validation above. For results locations and the 14-day Dependabot version-update cooldown, see [Advisory Checks and Action Update Review](docs/governance/release-process.md#4-advisory-checks-and-action-update-review).

## Coding & Formatting Standards

- Maintain compatibility with both **Windows PowerShell 5.1 (`Desktop`)** and **PowerShell 7+ (`Core`)** — see [Coding Standards](docs/governance/coding-standards.md) for the full 46-rule static analysis policy and conventions.
- Follow the formatting and encoding rules in `.editorconfig` and `.gitattributes` (or run `.\Invoke-Build.ps1 -FixEncoding -Format`):
  - UTF-8 without BOM, **CRLF** for `.ps1`, `.psm1`, `.psd1`, and `.ps1xml`
  - UTF-8 without BOM, **LF** for Markdown (`*.md`), conceptual help (`en-US/*.help.txt`), YAML, and dotfiles
- Add or update Pester tests in the relevant suite under `tests/powershell/` for behavioral changes and bug fixes (see [Test Strategy](docs/verification/test-strategy.md) and [Release Process](docs/governance/release-process.md)).
- Update relevant documentation (`README.md`, `docs/`, `en-US/about_PSAwake.help.txt`, `CHANGELOG.md`, or comment-based help) when changing user-facing behavior.

## Submitting a Pull Request

1. Fork the repository and create a branch from `main`.
2. Keep changes small and scoped to a single fix or feature.
3. Run `.\Invoke-Build.ps1 -Format -Coverage` locally and confirm all gates pass.
4. Open a pull request using the PR template and link any related issue.

The [Contributor Workflow](docs/governance/contributor-workflow.md) describes the optional PowerShell helper, the equivalent manual steps, and CI evidence reporting. Neither the helper, GitHub CLI, nor AI is required to contribute.

## Code of Conduct

All participants are expected to follow the [Code of Conduct](CODE_OF_CONDUCT.md).
