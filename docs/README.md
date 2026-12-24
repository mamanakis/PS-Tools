# PSAwake — Documentation Index

Welcome to the **PSAwake** engineering, operations, and governance documentation tree (`v2.5.0`). Start with the [PowerShell file map](architecture/detailed-design.md#powershell-file-relationships), the [repository support map](#documentation-and-repository-support-files), or the [GitHub automation map](architecture/system-architecture.md#6-local-build--cicd-pipeline-architecture).

---

## Audience Navigation Guide

| Audience | Recommended Documents | Purpose |
|---|---|---|
| **Users & Operators** | [User Guide](operations/user-guide.md)<br>[Installation & Deployment](operations/installation-and-deployment.md)<br>[Troubleshooting](operations/troubleshooting.md) | Cmdlet parameters, pipeline recipes, offline/enterprise `AllSigned` setup, `$PROFILE` badge, and operational caveats. |
| **Developers & Contributors** | [Coding Standards](governance/coding-standards.md)<br>[Detailed Design](architecture/detailed-design.md)<br>[Test Strategy](verification/test-strategy.md) | Dual-edition PowerShell 5.1/7+ conventions, 46-rule PSScriptAnalyzer policy, PowerShell file relationships, and Pester mock seams. |
| **Architects & Porters** | [System Architecture](architecture/system-architecture.md)<br>[Behavioral Specification](requirements/behavioral-spec.md)<br>[ADR Index](architecture/adr/README.md) | Runtime views, per-thread lock stack lifecycle, language-agnostic Win32 FFI contracts, conformance vectors, and design trade-offs. |
| **QA, Security & Release** | [Software Requirements (SRS)](requirements/srs.md)<br>[Traceability Matrix (RTM)](verification/traceability-matrix.md)<br>[Release Process](governance/release-process.md) | ISO/IEC/IEEE 29148 requirements (`FR-01`..`FR-11`, `NFR-01`..`NFR-08`), V-Model test mapping, and tag-driven release gates. |

---

## Documentation Tree Overview

- **Requirements (`docs/requirements/`)**
  - [Software Requirements Specification (SRS)](requirements/srs.md) — Functional, non-functional, error contract, and file inventory requirements.
  - [Language-Agnostic Behavioral Specification](requirements/behavioral-spec.md) — Win32 FFI bitmasks, state machine algorithms, time resolution rules, and test vectors.
- **Architecture (`docs/architecture/`)**
  - [System & Software Architecture](architecture/system-architecture.md) — Context, runtime layering, per-thread stack sequence, DST resolution, offline packaging, CI/CD, and advisory security workflows.
  - [Detailed Design & Testability Rationale](architecture/detailed-design.md) — PowerShell file relationships, function allocation, Pester mock seams, and test suite structure.
  - [Architecture Decision Records (`adr/`)](architecture/adr/README.md) — Index of numbered ADRs (`ADR-001` through `ADR-004`).
- **Verification (`docs/verification/`)**
  - [Test Strategy](verification/test-strategy.md) — pinned Pester test isolation, dual-edition CI matrix, static analysis, and `>= 85%` coverage gate.
  - [Requirements Traceability Matrix (RTM)](verification/traceability-matrix.md) — Bidirectional mapping across SRS, Behavioral Spec, Detailed Design, and `PSAwake.Tests.ps1`.
- **Operations (`docs/operations/`)**
  - [User Guide](operations/user-guide.md) — Complete cmdlet reference (`Start-Awake`, `Invoke-WithAwake`, `Get-AwakeStatus`), ETS properties, and CLI patterns.
  - [Installation & Deployment](operations/installation-and-deployment.md) — Verified release install, offline `Install-PSAwake.ps1`, transactional staging, `AllSigned` signing, and `$PROFILE` prompt badge.
  - [Troubleshooting](operations/troubleshooting.md) — GPO lock screens, hardware sleep triggers, `powercfg /requests`, DST spring-forward errors, and detached launchers.
- **Governance (`docs/governance/`)**
  - [Coding Standards](governance/coding-standards.md) — Engine compatibility, file encodings, formatting, 46 PSScriptAnalyzer rules, and stream/error discipline.
  - [Repository Tools](governance/repository-tools.md) — How to run the staged checks, contributor helpers, and CI/release tooling.
  - [Contributor Workflow](governance/contributor-workflow.md) — Manual and guided contribution paths and CI evidence.
  - [Release Process](governance/release-process.md) — SemVer versioning, Keep a Changelog conventions, local `Invoke-Build.ps1` gates, and `release.yml` publishing.

---

## Documentation and Repository Support Files

This map shows how readers navigate the docs and how the supporting files guide contributors. These links and conventions are separate from the files PowerShell loads at runtime.

```mermaid
flowchart TB
    Root["README.md<br/>Project overview and quick start"]
    Index["docs/README.md<br/>Documentation index"]
    Root --> Index
    Index --> Requirements["requirements/<br/>srs.md and behavioral-spec.md"]
    Index --> Architecture["architecture/<br/>system-architecture.md and detailed-design.md<br/>adr/README.md and ADRs 001–004"]
    Index --> Verification["verification/<br/>test-strategy.md and traceability-matrix.md"]
    Index --> Operations["operations/<br/>user-guide.md, installation-and-deployment.md,<br/>and troubleshooting.md"]
    Index --> Governance["governance/<br/>coding-standards.md and release-process.md"]
    Requirements -. requirements traced to tests .-> Verification
    Architecture -. design and test rationale .-> Verification

    Root --> Contributing["CONTRIBUTING.md"]
    Contributing -->|local checks| Build["Invoke-Build.ps1"]
    Contributing -->|issue and PR process| Templates[".github/pull_request_template.md<br/>.github/ISSUE_TEMPLATE/<br/>bug_report.md, feature_request.md, config.yml"]
    Contributing --> Conduct["CODE_OF_CONDUCT.md"]
    Root --> Support["SUPPORT.md"]
    Support --> Operations
    Support --> Security["SECURITY.md<br/>Private vulnerability reporting"]
    Root --> Changelog["CHANGELOG.md<br/>Version history and release notes source"]
    Root --> License["LICENSE<br/>Distribution terms"]
    Style[".editorconfig and .gitattributes"] -. line-ending and encoding conventions .-> Build
    Ignore[".gitignore"] -->|excludes generated files| Output["dist/ and local test or coverage reports"]
```

See [Advisory Security Checks and Action Updates](architecture/system-architecture.md#advisory-security-checks-and-action-updates) for Trivy, zizmor, Pinact, and Dependabot. For the separately shipped help topic, see below.

---

## Native PowerShell Help (`Get-Help`)

In addition to Markdown documentation, `PSAwake` ships with comment-based help and conceptual topic help inside PowerShell:

```powershell
Get-Help about_PSAwake
Get-Help Start-Awake -Full
Get-Help Invoke-WithAwake -Full
Get-Help Get-AwakeStatus -Full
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
