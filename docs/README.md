# PSAwake — Documentation Index

**PSAwake** is the product and PowerShell module; **PS-Tools** is the source repository. This index describes the current source revision. To read documentation for an installed release, browse the matching release tag.

---

## Audience Navigation Guide

| Audience | Recommended Documents | Purpose |
|---|---|---|
| **Users & Operators** | [User Guide](operations/user-guide.md)<br>[Installation & Deployment](operations/installation-and-deployment.md)<br>[Troubleshooting](operations/troubleshooting.md) | Cmdlet parameters, pipeline recipes, offline/enterprise `AllSigned` setup, `$PROFILE` badge, and operational caveats. |
| **Developers & Contributors** | [Coding Standards](governance/coding-standards.md)<br>[Detailed Design](architecture/detailed-design.md)<br>[Test Strategy](verification/test-strategy.md) | Dual-edition PowerShell 5.1/7+ conventions, PSScriptAnalyzer policy, PowerShell file relationships, and Pester mock seams. |
| **Architects & Porters** | [System Architecture](architecture/system-architecture.md)<br>[Behavioral Specification](requirements/behavioral-spec.md)<br>[ADR Index](architecture/adr/README.md) | Runtime views, per-thread lock stack lifecycle, language-agnostic Win32 FFI contracts, conformance vectors, and design trade-offs. |
| **QA, Security & Release** | [Software Requirements (SRS)](requirements/srs.md)<br>[Traceability Matrix (RTM)](verification/traceability-matrix.md)<br>[Release Process](governance/release-process.md) | Requirements, test mapping, and tag-triggered release gates. |

For the launcher design, see [ADR-005: Brokered Launch Tracking](architecture/adr/ADR-005-brokered-launch-tracking.md).

---

## Documentation Tree Overview

- **Requirements (`docs/requirements/`)**
  - [Software Requirements Specification (SRS)](requirements/srs.md) — Functional and non-functional requirements and the error contract.
  - [Language-Agnostic Behavioral Specification](requirements/behavioral-spec.md) — Win32 FFI bitmasks, state machine algorithms, time resolution rules, and test vectors.
- **Architecture (`docs/architecture/`)**
  - [System & Software Architecture](architecture/system-architecture.md) — Context, runtime layering, per-thread stack sequence, DST resolution, offline packaging, CI/CD, and shared security workflows.
  - [Detailed Design & Testability Rationale](architecture/detailed-design.md) — PowerShell file relationships, function allocation, Pester mock seams, and test suite structure.
  - [Architecture Decision Records (`adr/`)](architecture/adr/README.md) — Index of architecture decisions and rationale, including [detached Awake requests](architecture/adr/ADR-006-detached-awake-requests.md).
- **Verification (`docs/verification/`)**
  - [Test Strategy](verification/test-strategy.md) — Pinned Pester test isolation, the dual-edition CI matrix, static analysis, and coverage policy.
  - [Requirements Traceability Matrix (RTM)](verification/traceability-matrix.md) — Bidirectional mapping across SRS, Behavioral Spec, Detailed Design, and the test suites.
- **Operations (`docs/operations/`)**
  - [User Guide](operations/user-guide.md) — Exported command reference, Extended Type System (ETS) properties, and recipes.
  - [Installation & Deployment](operations/installation-and-deployment.md) — Verified release install, offline `Install-PSAwake.ps1`, transactional staging, `AllSigned` signing, and `$PROFILE` prompt badge.
  - [Troubleshooting](operations/troubleshooting.md) — GPO lock screens, hardware sleep triggers, `powercfg /requests`, DST spring-forward errors, and detached launchers.
- **Governance (`docs/governance/`)**
  - [Coding Standards](governance/coding-standards.md) — Engine compatibility, file encodings, formatting, PSScriptAnalyzer rules, and stream/error discipline.
  - [Repository Tools](governance/repository-tools.md) — How to run the staged checks, contributor helpers, and CI/release tooling.
  - [Contributor Workflow](governance/contributor-workflow.md) — Manual and guided contribution paths and CI evidence.
  - [Release Process](governance/release-process.md) — SemVer versioning, Keep a Changelog conventions, local `Invoke-Build.ps1` gates, and `release.yml` publishing.

---

## Documentation and Repository Support Files

Use this map to distinguish installed files, contributor tooling, and generated artifacts. For load order and packaging relationships, see [Detailed Design](architecture/detailed-design.md#powershell-file-relationships).

| Role | Authoritative paths and contents |
|---|---|
| **Module and native help** | [`PSAwake.psd1`](../PSAwake.psd1) declares `ModuleVersion`, `FunctionsToExport`, `AliasesToExport`, and the load configuration. It ships with [`PSAwake.psm1`](../PSAwake.psm1), [`PSAwake.Worker.ps1`](../PSAwake.Worker.ps1) for detached requests, [`PSAwake.Types.ps1xml`](../PSAwake.Types.ps1xml), [`PSAwake.Format.ps1xml`](../PSAwake.Format.ps1xml), and [`en-US/about_PSAwake.help.txt`](../en-US/about_PSAwake.help.txt). |
| **Source checkout wrappers** | [`PSAwake.ps1`](../PSAwake.ps1) and [`Export-AwakeAgentSkills.ps1`](../Export-AwakeAgentSkills.ps1) wrap module functions; neither is an installed module file. |
| **Build and contributor configuration** | [`Invoke-Build.ps1`](../Invoke-Build.ps1) runs the gates. [`PSAwake.BuildSettings.psd1`](../PSAwake.BuildSettings.psd1) defines pinned tool versions, quality targets, contributor test targets, coverage targets, and the default coverage floor. [`PSScriptAnalyzerSettings.psd1`](../PSScriptAnalyzerSettings.psd1) defines analyzer and formatter rules. [Repository Tools](governance/repository-tools.md) covers helper scripts, Python tooling, and the optional Git hook. |
| **Tests** | [`tests/powershell/`](../tests/powershell/) contains the runtime, status, [background](../tests/powershell/PSAwake.Background.Tests.ps1), and tooling suites selected explicitly by the normal build; [`tests/acceptance/PSAwake.Installer.Tests.ps1`](../tests/acceptance/PSAwake.Installer.Tests.ps1) runs separately against the exact installer; [`tests/python/test_psawake_tools.py`](../tests/python/test_psawake_tools.py) exercises contributor tools. |
| **Automation** | The [workflow map](architecture/system-architecture.md#6-local-build--cicd-pipeline-architecture) distinguishes CI, release, and shared security jobs. |
| **Installer and release assets** | [`Build-PSAwakeInstaller.ps1`](../Build-PSAwakeInstaller.ps1) generates `dist/Install-PSAwake.ps1`; [`Install-PSAwakeVerified.ps1`](../Install-PSAwakeVerified.ps1) verifies and runs the stable release download. [`PACKAGE-README.md`](../PACKAGE-README.md) supplies the release ZIP readme; [`CHANGELOG.md`](../CHANGELOG.md) supplies release notes. See [Release Process](governance/release-process.md) for the archive and signed checksum manifest. |
| **Agent guidance** | [`AGENTS.md`](../AGENTS.md) and [`.agents/skills/`](../.agents/skills/) guide repository work. `Export-AwakeAgentSkills` uses embedded templates in [`PSAwake.psm1`](../PSAwake.psm1); the export is not a copy of the repository's full skill set. |

See [Community & Security](#community--security) below for contributor, support, and reporting policies.

## Support and verification scope

| Scope | What it means |
|---|---|
| **Module runtime** | PSAwake targets Windows with **Windows PowerShell 5.1 (Desktop)** or **PowerShell 7 (Core)**. The [module manifest](../PSAwake.psd1) declares PowerShell compatibility. Normal module use has no external dependencies. |
| **Contributor builds** | The pinned Pester 6 build gates run on Windows PowerShell 5.1 or PowerShell 7.4 or later on Windows. See [Development Prerequisites](../CONTRIBUTING.md#development-prerequisites) and the shared [build settings](../PSAwake.BuildSettings.psd1). These are not module runtime requirements. The verified-download bootstrap separately requires Cosign; see [Installation & Deployment](operations/installation-and-deployment.md). |
| **Test evidence** | The [CI and release workflows](../.github/workflows/) exercise Windows PowerShell 5.1 and PowerShell 7 on the Windows runner matrix. Release acceptance summaries report the actual Windows build and PowerShell version. This demonstrates those configurations, not every Windows build, CPU architecture, or PowerShell 7 version. See [Test Strategy](verification/test-strategy.md). |

---

## Native PowerShell Help (`Get-Help`)

In addition to Markdown documentation, `PSAwake` ships with comment-based help and conceptual topic help inside PowerShell:

```powershell
Get-Help about_PSAwake
Get-Help Start-Awake -Full
Get-Help Invoke-WithAwake -Full
Get-Help Get-AwakeStatus -Full
Get-Help Stop-Awake -Full
Get-Help Export-AwakeAgentSkills -Full
```

---

## Community & Security

- [Root Overview (`README.md`)](../README.md) — Project quickstart and summary.
- [Changelog (`CHANGELOG.md`)](../CHANGELOG.md) — Release history following Keep a Changelog and SemVer.
- [Contributing Guide (`CONTRIBUTING.md`)](../CONTRIBUTING.md) — Local setup, validation commands, and pull request workflow.
- [Security Policy (`SECURITY.md`)](../SECURITY.md) — Supported versions and private GitHub Security Advisory reporting.
- [Support (`SUPPORT.md`)](../SUPPORT.md) — Help resources and issue routing.
- [Code of Conduct (`CODE_OF_CONDUCT.md`)](../CODE_OF_CONDUCT.md) — Contributor Covenant v2.1 standards.
