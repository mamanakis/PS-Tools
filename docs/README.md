# PSAwake — Documentation Index

Welcome to the **PSAwake** engineering, operations, and governance documentation tree (`v2.2.0`). Use the audience guide and directory map below to jump directly to the right reference.

---

## Audience Navigation Guide

| Audience | Recommended Documents | Purpose |
|---|---|---|
| **Users & Operators** | [User Guide](operations/user-guide.md)<br>[Installation & Deployment](operations/installation-and-deployment.md)<br>[Troubleshooting](operations/troubleshooting.md) | Cmdlet parameters, pipeline recipes, offline/enterprise `AllSigned` setup, `$PROFILE` badge, and operational caveats. |
| **Developers & Contributors** | [Coding Standards](governance/coding-standards.md)<br>[Detailed Design](architecture/detailed-design.md)<br>[Test Strategy](verification/test-strategy.md) | Dual-edition PowerShell 5.1/7+ conventions, 46-rule PSScriptAnalyzer policy, 14-function layout, and Pester mock seams. |
| **Architects & Porters** | [System Architecture](architecture/system-architecture.md)<br>[Behavioral Specification](requirements/behavioral-spec.md)<br>[ADR Index](architecture/adr/README.md) | Runtime views, per-thread lock stack lifecycle, language-agnostic Win32 FFI contracts, conformance vectors, and design trade-offs. |
| **QA, Security & Release** | [Software Requirements (SRS)](requirements/srs.md)<br>[Traceability Matrix (RTM)](verification/traceability-matrix.md)<br>[Release Process](governance/release-process.md) | ISO/IEC/IEEE 29148 requirements (`FR-01`..`FR-11`, `NFR-01`..`NFR-08`), V-Model test mapping, and tag-driven release gates. |

---

## Documentation Tree Overview

- **Requirements (`docs/requirements/`)**
  - [Software Requirements Specification (SRS)](requirements/srs.md) — Functional, non-functional, error contract, and file inventory requirements.
  - [Language-Agnostic Behavioral Specification](requirements/behavioral-spec.md) — Win32 FFI bitmasks, state machine algorithms, time resolution rules, and test vectors.
- **Architecture (`docs/architecture/`)**
  - [System & Software Architecture](architecture/system-architecture.md) — Context, runtime layering, per-thread stack sequence, DST resolution, offline compiler, and CI/CD views.
  - [Detailed Design & Testability Rationale](architecture/detailed-design.md) — Allocation of all 14 module functions, Pester mock seams, and test suite structure.
  - [Architecture Decision Records (`adr/`)](architecture/adr/README.md) — Index of numbered ADRs (`ADR-001` through `ADR-004`).
- **Verification (`docs/verification/`)**
  - [Test Strategy](verification/test-strategy.md) — Pester 5+/6+ test isolation, dual-edition CI matrix, static analysis, and `>= 85%` coverage gate.
  - [Requirements Traceability Matrix (RTM)](verification/traceability-matrix.md) — Bidirectional mapping across SRS, Behavioral Spec, Detailed Design, and `PSAwake.Tests.ps1`.
- **Operations (`docs/operations/`)**
  - [User Guide](operations/user-guide.md) — Complete cmdlet reference (`Start-Awake`, `Invoke-WithAwake`, `Get-AwakeStatus`), ETS properties, and CLI patterns.
  - [Installation & Deployment](operations/installation-and-deployment.md) — Web install (`irm | iex`), offline `Install-PSAwake.ps1`, transactional staging, `AllSigned` signing, and `$PROFILE` prompt badge.
  - [Troubleshooting](operations/troubleshooting.md) — GPO lock screens, hardware sleep triggers, `powercfg /requests`, DST spring-forward errors, and detached launchers.
- **Governance (`docs/governance/`)**
  - [Coding Standards](governance/coding-standards.md) — Engine compatibility, file encodings, formatting, 46 PSScriptAnalyzer rules, and stream/error discipline.
  - [Release Process](governance/release-process.md) — SemVer versioning, Keep a Changelog conventions, local `Invoke-Build.ps1` gates, and `release.yml` publishing.

---

## Native PowerShell Help (`Get-Help`)

In addition to Markdown documentation, `PSAwake` ships with comment-based help and conceptual topic help inside PowerShell:

```powershell
Get-Help about_PSAwake
Get-Help Start-Awake -Full
Get-Help Invoke-WithAwake -Full
Get-Help Get-AwakeStatus -Full
```

---

## Community & Security

- [Root Overview (`README.md`)](../README.md) — Project quickstart and summary.
- [Changelog (`CHANGELOG.md`)](../CHANGELOG.md) — Release history following Keep a Changelog and SemVer.
- [Contributing Guide (`CONTRIBUTING.md`)](../CONTRIBUTING.md) — Local setup, validation commands, and pull request workflow.
- [Security Policy (`SECURITY.md`)](../SECURITY.md) — Supported versions and private GitHub Security Advisory reporting.
- [Support (`SUPPORT.md`)](../SUPPORT.md) — Help resources and issue routing.
- [Code of Conduct (`CODE_OF_CONDUCT.md`)](../CODE_OF_CONDUCT.md) — Contributor Covenant v2.1 standards.
