# PSAwake — Documentation Tree & Refactoring Blueprint

This document maps how all current Markdown (`.md`) documentation and PowerShell in-file comment-based help (`Get-Help`) tie together in the repository today, followed by a proposed refactoring into a standard systems engineering and architecture documentation tree and a handoff prompt for another agent to execute the migration.

---

## 1. Current Documentation & In-File Help Topology

### 1.1 Current Repository Documentation & Artifact Cross-Reference Graph

Twelve Markdown files currently reside flat in the repository root (8 engineering/user docs plus 4 GitHub community health docs), alongside 4 GitHub issue/PR template files under `.github/`. Most engineering docs reference PowerShell source, test, and CI/CD files, while the new GitHub community health files link into `README.md`, `usage.md`, `CHANGELOG.md`, and `Invoke-Build.ps1`—but cross-links **between** engineering docs and `.LINK` references from in-file `Get-Help` blocks remain largely absent.

```mermaid
flowchart TB
    subgraph ROOT_MD["Repository Root — Engineering & User Markdown Files (8 files)"]
        README["README.md<br/>Landing page, install, examples, gates, community links"]
        USAGE["usage.md<br/>Command & installer guide, recipes, caveats"]
        REQ["requirements.md<br/>SRS: FR, NFR, Error Contract, Inventory<br/>(Header still v2.1.0; omits GitHub health docs)"]
        SPEC["specification.md<br/>Language-agnostic behavioral spec & vectors<br/>(Header still v2.1.0)"]
        ARCH["architecture.md<br/>System context, runtime, DST, installer, CI"]
        DESIGN["design.md<br/>Function allocation, Pester seams, trade-offs<br/>(Lists 13 funcs; code has 14)"]
        STANDARDS["coding-standards.md<br/>Style, encodings, 46 PSSA rules, testing, release"]
        CHANGELOG["CHANGELOG.md<br/>Keep a Changelog / SemVer history (v2.2.0 + Unreleased)"]
    end

    subgraph GH_HEALTH["Repository Root — GitHub Community Health Docs (4 files)"]
        CONTRIB["CONTRIBUTING.md<br/>Prereqs, local gates, PR workflow"]
        COC["CODE_OF_CONDUCT.md<br/>Contributor Covenant v2.1"]
        SEC["SECURITY.md<br/>Supported 2.2.x, advisories, security model"]
        SUP["SUPPORT.md<br/>Doc pointers, Get-Help, issue links"]
    end

    subgraph GH_TEMPLATES[".github/ — Issue & PR Templates (4 files)"]
        PR_TPL[".github/pull_request_template.md<br/>Summary, issue link, build/test/doc checklist"]
        ISS_TPL[".github/ISSUE_TEMPLATE/<br/>bug_report.md, feature_request.md, config.yml"]
    end

    subgraph IN_FILE_HELP["In-File Comment-Based Help (Get-Help)"]
        HELP_PSM["PSAwake.psm1<br/>3 exported functions documented:<br/>Get-AwakeStatus, Start-Awake, Invoke-WithAwake<br/>(11 private helpers undocumented; no .LINK)"]
        HELP_BUILD_INST["Build-PSAwakeInstaller.ps1<br/>Script help + embedded Install-PSAwake.ps1 help<br/>(No .LINK tags)"]
        HELP_INVOKE["Invoke-Build.ps1<br/>Script-level build gate help<br/>(No .LINK tags)"]
    end

    subgraph CODE_AND_CI["Module, Metadata, Tests & CI/CD Artifacts"]
        PSD1["PSAwake.psd1<br/>Manifest v2.2.0, PSData, ReleaseNotes<br/>(No HelpInfoURI)"]
        XML["PSAwake.Types.ps1xml<br/>PSAwake.Format.ps1xml"]
        TESTS["PSAwake.Tests.ps1<br/>14 Describe blocks (Pester 5+/6+)"]
        PSSA["PSScriptAnalyzerSettings.psd1<br/>46 rules + formatting policy"]
        CI[".github/workflows/<br/>ci.yml & release.yml"]
        GEN_INST["dist/Install-PSAwake.ps1<br/>(Generated offline installer)"]
    end

    %% Existing doc-to-doc links
    README --> CONTRIB
    README --> SEC
    README --> SUP
    README --> COC
    CONTRIB --> SEC
    CONTRIB --> COC
    CONTRIB --> README
    CONTRIB --> CHANGELOG
    CONTRIB --> PR_TPL
    SUP --> README
    SUP --> USAGE
    SUP --> ISS_TPL
    PR_TPL --> CHANGELOG
    CHANGELOG --> GH_HEALTH
    CHANGELOG --> GH_TEMPLATES
    REQ --> README
    REQ --> CHANGELOG
    ARCH --> CHANGELOG
    STANDARDS --> CHANGELOG

    %% Doc-to-code/CI references
    README --> PSD1
    README --> HELP_PSM
    README --> XML
    README --> TESTS
    README --> PSSA
    README --> HELP_BUILD_INST
    README --> GEN_INST
    README --> HELP_INVOKE
    README --> CI

    CONTRIB --> HELP_INVOKE
    CONTRIB --> PSSA
    CONTRIB --> TESTS
    CONTRIB --> HELP_BUILD_INST
    SEC --> GEN_INST
    SUP --> HELP_PSM
    PR_TPL --> HELP_INVOKE
    PR_TPL --> TESTS

    USAGE --> PSD1
    USAGE --> HELP_PSM
    USAGE --> XML
    USAGE --> GEN_INST

    REQ --> PSD1
    REQ --> HELP_PSM
    REQ --> XML
    REQ --> TESTS
    REQ --> PSSA
    REQ --> HELP_BUILD_INST
    REQ --> GEN_INST
    REQ --> HELP_INVOKE
    REQ --> CI

    ARCH --> PSD1
    ARCH --> HELP_PSM
    ARCH --> XML
    ARCH --> HELP_BUILD_INST
    ARCH --> GEN_INST
    ARCH --> HELP_INVOKE
    ARCH --> CI

    DESIGN --> PSD1
    DESIGN --> HELP_PSM
    DESIGN --> XML
    DESIGN --> TESTS
    DESIGN --> HELP_BUILD_INST
    DESIGN --> GEN_INST
    DESIGN --> HELP_INVOKE

    STANDARDS --> PSD1
    STANDARDS --> HELP_PSM
    STANDARDS --> XML
    STANDARDS --> TESTS
    STANDARDS --> PSSA
    STANDARDS --> HELP_BUILD_INST
    STANDARDS --> GEN_INST
    STANDARDS --> HELP_INVOKE
    STANDARDS --> CI

    CHANGELOG --> HELP_PSM
    CHANGELOG --> XML
    CHANGELOG --> TESTS
    CHANGELOG --> PSSA
    CHANGELOG --> HELP_BUILD_INST
    CHANGELOG --> GEN_INST
    CHANGELOG --> HELP_INVOKE
    CHANGELOG --> CI

    %% Code-to-doc coupling
    CI -. "Extracts vX.Y.Z notes" .-> CHANGELOG
    HELP_INVOKE -. "Normalizes LF endings" .-> README
    HELP_INVOKE -. "Normalizes LF endings" .-> CHANGELOG
    HELP_INVOKE -. "Normalizes LF endings" .-> GH_HEALTH
    HELP_INVOKE -. "Normalizes LF endings" .-> GH_TEMPLATES
    TESTS -. "Copies into $TestDrive sandbox" .-> README
    TESTS -. "Copies into $TestDrive sandbox" .-> CHANGELOG
```

### 1.2 Current In-File PowerShell Help (`Get-Help`) vs. Markdown Coverage

```mermaid
flowchart LR
    subgraph MODULE["PSAwake.psm1"]
        SA["Start-Awake (awake)<br/>.SYNOPSIS .DESCRIPTION<br/>.PARAMETER .EXAMPLE"]
        IWA["Invoke-WithAwake (iawake)<br/>.SYNOPSIS .DESCRIPTION<br/>.PARAMETER .EXAMPLE"]
        GAS["Get-AwakeStatus (awakestatus, gawake)<br/>.SYNOPSIS .DESCRIPTION<br/>.PARAMETER .EXAMPLE"]
        PRIV["11 Private Helpers<br/>No comment help<br/>(ExportedOnly = $true)"]
    end

    subgraph SCRIPTS["Build & Packaging Scripts"]
        BPI["Build-PSAwakeInstaller.ps1<br/>.SYNOPSIS .DESCRIPTION<br/>.PARAMETER .EXAMPLE"]
        EMB["Embedded Install-PSAwake.ps1<br/>.SYNOPSIS .PARAMETER<br/>(No .DESCRIPTION / .EXAMPLE)"]
        IB["Invoke-Build.ps1<br/>.SYNOPSIS .DESCRIPTION<br/>.PARAMETER .EXAMPLE"]
    end

    subgraph GAPS["Current Help & Doc Gaps"]
        G1["No .LINK tags in any script or cmdlet"]
        G2["No en-US/about_PSAwake.help.txt conceptual help"]
        G3["No formal Requirements Traceability Matrix (RTM)"]
        G4["No Architecture Decision Records (ADRs)"]
        G5["Version/content drift: requirements.md & specification.md<br/>at v2.1.0; design.md & architecture.md still mention<br/>$script:AwakeStack / 13 functions; inventory omits GitHub docs"]
        G6["GitHub health doc coupling: SUPPORT.md links to root usage.md;<br/>CONTRIBUTING.md does not link to coding-standards.md"]
    end

    SA -. "Missing links" .-> G1
    IWA -. "Missing links" .-> G1
    GAS -. "Missing links" .-> G1
    BPI -. "Missing links" .-> G1
    EMB -. "Missing links" .-> G1
    IB -. "Missing links" .-> G1
    MODULE -. "Missing conceptual topic" .-> G2
```

---

## 2. Proposed Refactored Systems Engineering & Architecture Document Tree

### 2.1 Target Directory & Document Hierarchy

This structure separates **root repository entrypoints** from a structured `docs/` tree aligned with standard systems engineering practices (ISO/IEC/IEEE 29148 requirements, ISO/IEC/IEEE 42010 architecture views, ADRs, V-Model verification traceability, operations runbooks, and governance) while wiring PowerShell's native `Get-Help` system directly into the tree.

```mermaid
flowchart TB
    REPO["PS-Tools/ (Repository Root)"]

    subgraph ROOT_FILES["Root Entrypoints & Module Runtime"]
        R_README["README.md<br/>Concise overview, quickstart & docs index"]
        R_CHANGELOG["CHANGELOG.md<br/>Release history (parsed by release.yml)"]
        R_LICENSE["LICENSE"]
        R_SRC["PSAwake.psd1 / PSAwake.psm1<br/>PSAwake.Types.ps1xml / PSAwake.Format.ps1xml<br/>PSAwake.Tests.ps1 / Build-PSAwakeInstaller.ps1<br/>Invoke-Build.ps1"]
        R_ABOUT["en-US/about_PSAwake.help.txt<br/>Native PowerShell conceptual help"]
    end

    subgraph ROOT_COMMUNITY["GitHub Community Health & Templates (GitHub-Discovered Paths)"]
        R_CONTRIB["CONTRIBUTING.md<br/>PR workflow -> links to docs/governance/ & docs/verification/"]
        R_COC["CODE_OF_CONDUCT.md<br/>Contributor Covenant v2.1"]
        R_SEC["SECURITY.md<br/>Supported versions, advisories -> links to docs/operations/"]
        R_SUP["SUPPORT.md<br/>Support routing -> links to docs/operations/user-guide.md & troubleshooting.md"]
        R_GH_TPL[".github/<br/>pull_request_template.md<br/>ISSUE_TEMPLATE/{bug_report.md, feature_request.md, config.yml}<br/>workflows/{ci.yml, release.yml}"]
    end

    subgraph DOCS["docs/ — Systems Engineering & Architecture Tree"]
        D_INDEX["docs/README.md<br/>Documentation Map & Audience Guide"]

        subgraph D_REQ["docs/requirements/ (ISO/IEC/IEEE 29148)"]
            D_SRS["srs.md<br/>(from requirements.md)<br/>FR, NFR, Error Contract"]
            D_SPEC["behavioral-spec.md<br/>(from specification.md)<br/>Win32 FFI, State Machine, Vectors"]
        end

        subgraph D_ARCH["docs/architecture/ (ISO/IEC/IEEE 42010)"]
            D_SAD["system-architecture.md<br/>(from architecture.md)<br/>Context, Runtime, DST, CI/CD Views"]
            D_DES["detailed-design.md<br/>(from design.md)<br/>Module Allocation & Pester Mock Seams"]
            subgraph D_ADR["docs/architecture/adr/"]
                ADR_IDX["README.md (ADR Index)"]
                ADR_001["ADR-001-win32-interop-over-synthetic-input.md"]
                ADR_002["ADR-002-thread-local-lock-stacks.md"]
                ADR_003["ADR-003-single-quoted-installer-packaging.md"]
                ADR_004["ADR-004-ets-types-and-format-split.md"]
            end
        end

        subgraph D_VER["docs/verification/ (V-Model Verification)"]
            D_TEST["test-strategy.md<br/>Pester 5/6, PS 5.1/7+, >=85% Coverage"]
            D_RTM["traceability-matrix.md<br/>FR/NFR <-> Spec <-> Design <-> Pester Tests"]
        end

        subgraph D_OPS["docs/operations/ (User & Ops Guides)"]
            D_USER["user-guide.md<br/>(from usage.md)<br/>Cmdlet Reference & Recipes"]
            D_INST["installation-and-deployment.md<br/>irm|iex, Offline, AllSigned, Profile Badge"]
            D_TS["troubleshooting.md<br/>GPO Lock Screen, Lid Close, DST, powercfg"]
        end

        subgraph D_GOV["docs/governance/ (Standards & Release)"]
            D_STD["coding-standards.md<br/>(from coding-standards.md)<br/>Encoding, PSSA 46 Rules, Style"]
            D_REL["release-process.md<br/>SemVer, Invoke-Build.ps1, release.yml"]
        end
    end

    REPO --> ROOT_FILES
    REPO --> ROOT_COMMUNITY
    REPO --> DOCS

    DOCS --> D_INDEX
    DOCS --> D_REQ
    DOCS --> D_ARCH
    DOCS --> D_VER
    DOCS --> D_OPS
    DOCS --> D_GOV
```

### 2.2 V-Model Traceability & `Get-Help` Integration Flow

```mermaid
flowchart LR
    subgraph LEFT["Definition & Architecture (Left Side of V)"]
        SRS["docs/requirements/srs.md<br/>FR-01..FR-11, NFR-01..NFR-08"]
        BSPEC["docs/requirements/behavioral-spec.md<br/>Contracts & Test Vectors"]
        SAD["docs/architecture/system-architecture.md<br/>Views & Lifecycles"]
        ADR["docs/architecture/adr/<br/>ADR-001..ADR-004"]
        DD["docs/architecture/detailed-design.md<br/>14 Functions & Mock Seams"]
    end

    subgraph IMPL["Implementation & Native Help (Base of V)"]
        CODE["PSAwake.psm1<br/>Build-PSAwakeInstaller.ps1<br/>Invoke-Build.ps1"]
        HELP["Comment-Based Help (.LINK)<br/>+ en-US/about_PSAwake.help.txt"]
    end

    subgraph RIGHT["Verification, Operations, Governance & Community (Right Side of V)"]
        TESTS["PSAwake.Tests.ps1<br/>14 Describe Suites"]
        RTM["docs/verification/traceability-matrix.md<br/>Bidirectional Coverage Map"]
        TSTRAT["docs/verification/test-strategy.md<br/>CI Matrix & >=85% Gate"]
        OPS["docs/operations/<br/>user-guide.md<br/>installation-and-deployment.md<br/>troubleshooting.md"]
        GOV["docs/governance/<br/>coding-standards.md<br/>release-process.md"]
        COMM["GitHub Community & Templates<br/>CONTRIBUTING.md | SECURITY.md<br/>SUPPORT.md | CODE_OF_CONDUCT.md<br/>.github/ISSUE_TEMPLATE/ & PR Template"]
    end

    SRS --> BSPEC --> SAD --> DD --> CODE
    SAD --> ADR
    CODE <--> HELP
    CODE --> TESTS
    TESTS --> RTM
    SRS -. "Verified by" .-> RTM
    BSPEC -. "Verified by" .-> RTM
    DD -. "Verified by" .-> RTM
    TSTRAT --> TESTS
    HELP -. ".LINK" .-> OPS
    HELP -. ".LINK" .-> GOV
    GOV -. "Enforces" .-> CODE
    GOV -. "Enforces" .-> TESTS
    COMM -. "Routes users & PRs" .-> OPS
    COMM -. "References" .-> GOV
    COMM -. "References" .-> TSTRAT
```

---

## 3. Handoff Prompt for Another Agent

Copy the prompt below and give it to another coding agent to execute the documentation refactoring across the repository.

````markdown
You are tasked with refactoring the documentation in the `PSAwake` (`PS-Tools`) repository from its current flat root-level Markdown layout into a standard systems engineering and architecture documentation tree under `docs/`, while integrating PowerShell's native in-file `Get-Help` system and eliminating current version/content drift.

### Context & Reference
- Review `doc-tree.md` first — it defines the current documentation topology, known drift items, and the target `docs/` tree.
- Keep `README.md`, `CHANGELOG.md`, `LICENSE`, and the GitHub community health files (`CONTRIBUTING.md`, `CODE_OF_CONDUCT.md`, `SECURITY.md`, `SUPPORT.md`) at the repository root, and keep issue/PR templates in `.github/` (`.github/pull_request_template.md`, `.github/ISSUE_TEMPLATE/{bug_report.md, feature_request.md, config.yml}`) so GitHub's native Community Profile, Security tab, and issue/PR templates remain automatically discovered. (Note also that `.github/workflows/release.yml`, `Invoke-Build.ps1`, and `PSAwake.Tests.ps1` expect `README.md`, `CHANGELOG.md`, and the community health files at their current paths.)
- Current module version in `PSAwake.psd1` is `2.2.0`. Reconcile all stale version headers (`2.1.0`) and outdated references (`$script:AwakeStack`, 13 functions instead of 14 including `Get-AwakeThreadStack`) during migration.

### Required Changes

1. **Create the `docs/` Directory Hierarchy and Migrate Existing Content**
   Use `git mv` where practical to preserve git history, then update internal relative links:
   - `docs/README.md` — Master documentation index with an audience-based navigation table (Users/Operators, Developers, Architects, QA/Auditors) plus a **Community & Security** section linking back to root `CONTRIBUTING.md`, `SECURITY.md`, `SUPPORT.md`, `CODE_OF_CONDUCT.md`, and `CHANGELOG.md`.
   - `docs/requirements/srs.md` — Migrated from `requirements.md` (update version header to `2.2.0` and update repository file inventory to include `docs/`, `en-US/`, `CONTRIBUTING.md`, `CODE_OF_CONDUCT.md`, `SECURITY.md`, `SUPPORT.md`, `.github/pull_request_template.md`, and `.github/ISSUE_TEMPLATE/`).
   - `docs/requirements/behavioral-spec.md` — Migrated from `specification.md` (update spec version to `2.2.0`, add thread-local stack ownership errors `CrossThreadAwakeExit` and `InvalidAwakeFrameOwnership`, merge-failure rollback behavior, and cross-date timezone `-Until` resolution).
   - `docs/architecture/system-architecture.md` — Migrated from `architecture.md` (update sequence diagram and prose from `$script:AwakeStack` to per-thread `$script:AwakeStacks`, and align CI/CD diagram with current `ci.yml` / `release.yml`).
   - `docs/architecture/detailed-design.md` — Migrated from `design.md` (update function count from 13 to 14 by adding `Get-AwakeThreadStack`, update `$script:AwakeStack` references to `$script:AwakeStacks`, and cross-link ADRs).
   - `docs/architecture/adr/` — Extract key engineering trade-offs from `design.md` into concise, numbered Architecture Decision Records:
     - `docs/architecture/adr/README.md` (ADR index)
     - `docs/architecture/adr/ADR-001-win32-interop-over-synthetic-input.md`
     - `docs/architecture/adr/ADR-002-thread-local-lock-stacks.md`
     - `docs/architecture/adr/ADR-003-single-quoted-installer-packaging.md`
     - `docs/architecture/adr/ADR-004-ets-types-and-format-split.md`
   - `docs/verification/test-strategy.md` — Document the Pester 5+/6+ test strategy, mock seam isolation, dual-edition matrix (Windows PowerShell 5.1 + PowerShell 7+), PSScriptAnalyzer 46-rule gate, and `>= 85%` coverage enforcement.
   - `docs/verification/traceability-matrix.md` — Create a Requirements Traceability Matrix (RTM) mapping `FR-01`..`FR-11` and `NFR-01`..`NFR-08` in `docs/requirements/srs.md` to sections in `docs/requirements/behavioral-spec.md`, functions in `docs/architecture/detailed-design.md`, and concrete `Describe`/`It` blocks in `PSAwake.Tests.ps1`.
   - `docs/operations/user-guide.md` — Migrated from `usage.md` (cmdlet reference and common recipes/patterns).
   - `docs/operations/installation-and-deployment.md` — Extracted and expanded from `README.md` and `usage.md` (`irm | iex`, offline `Install-PSAwake.ps1` parameters, transactional staging, `AllSigned` signing workflow, `$PROFILE` prompt badge).
   - `docs/operations/troubleshooting.md` — Extracted from `usage.md` and `README.md` (GPO inactivity lock screen, lid close / battery, `powercfg /requests`, DST spring-forward errors, detached GUI installers).
   - `docs/governance/coding-standards.md` — Migrated from `coding-standards.md` (update any root `.md` path references).
   - `docs/governance/release-process.md` — Document SemVer tagging (`vX.Y.Z`), `CHANGELOG.md` Keep a Changelog format, `Invoke-Build.ps1` gates, and `.github/workflows/release.yml` verification and publishing.

2. **Integrate Native PowerShell In-File Help (`Get-Help`)**
   - Create `en-US/about_PSAwake.help.txt` following PowerShell conceptual help conventions (plain text, UTF-8 without BOM, ~80-column wrap, with `TOPIC`, `SHORT DESCRIPTION`, `LONG DESCRIPTION`, `EXAMPLES`, `TROUBLESHOOTING NOTE`, and `SEE ALSO`).
   - Add `.LINK` sections to comment-based help in:
     - `PSAwake.psm1` (`Get-AwakeStatus`, `Start-Awake`, `Invoke-WithAwake`) linking sibling cmdlets, `about_PSAwake`, and the repository `docs/operations/user-guide.md` URL.
     - `Build-PSAwakeInstaller.ps1` (both script help and the embedded `Install-PSAwake.ps1` template help; also add `.DESCRIPTION` and `.EXAMPLE` to the embedded `Install-PSAwake.ps1` help) linking to `docs/operations/installation-and-deployment.md`.
     - `Invoke-Build.ps1` linking to `docs/governance/coding-standards.md` and `docs/governance/release-process.md`.
   - Decide whether `en-US/about_PSAwake.help.txt` should be bundled in the offline installer and release zip; if so, update `Build-PSAwakeInstaller.ps1`, `.github/workflows/release.yml`, and `PSAwake.Tests.ps1` cleanly (otherwise document it as repo/manual-copy help).

3. **Update Root Files, GitHub Community Health Docs, Cross-References & Tooling**
   - Streamline root `README.md` into a concise landing page with quickstart examples, a clear **Documentation Index** table linking into `docs/`, and the existing **Community & Security** links (`CONTRIBUTING.md`, `SECURITY.md`, `SUPPORT.md`, `CODE_OF_CONDUCT.md`).
   - Update the GitHub community health and template files so they integrate cleanly with the new `docs/` tree:
     - `SUPPORT.md`: Replace the `[usage.md](usage.md)` link with `docs/operations/user-guide.md` and add a link to `docs/operations/troubleshooting.md` (and mention `Get-Help about_PSAwake`).
     - `CONTRIBUTING.md`: Add cross-links to `docs/governance/coding-standards.md`, `docs/verification/test-strategy.md`, and `docs/governance/release-process.md`.
     - `SECURITY.md`: Add a reference to `docs/operations/installation-and-deployment.md` (SHA-256 verification and `AllSigned` deployment guidance) where helpful.
     - `.github/pull_request_template.md` and `.github/ISSUE_TEMPLATE/{bug_report.md, feature_request.md, config.yml}`: Verify no stale references to moved root `.md` files exist, and update doc checklist/help links to point to `docs/` as appropriate.
     - `CHANGELOG.md`: Keep existing released entries intact; document the `docs/` tree refactor under `## [Unreleased]`.
   - Search the entire repository (`Invoke-Build.ps1`, `PSAwake.Tests.ps1`, `Build-PSAwakeInstaller.ps1`, `PSAwake.psd1`, `CONTRIBUTING.md`, `CODE_OF_CONDUCT.md`, `SECURITY.md`, `SUPPORT.md`, `.github/**`, `.editorconfig`, `.gitattributes`) for references to moved root `.md` filenames (`requirements.md`, `specification.md`, `architecture.md`, `design.md`, `usage.md`, `coding-standards.md`) and update them to the new `docs/...` paths.
   - Update `Invoke-Build.ps1 -FixEncoding` so all `docs/**/*.md` files (and `en-US/*.help.txt` if added) are also normalized to UTF-8 without BOM + LF line endings while retaining the existing root community health and `.github/` template targets.
   - Remove the 6 migrated engineering/user root `.md` files (`requirements.md`, `specification.md`, `architecture.md`, `design.md`, `usage.md`, `coding-standards.md`) once migrated, keep `README.md`, `CHANGELOG.md`, `CONTRIBUTING.md`, `CODE_OF_CONDUCT.md`, `SECURITY.md`, and `SUPPORT.md` at the root, and verify every relative Markdown link across all `.md` files resolves with zero broken links.

4. **Constraints & Verification Gates**
   - Follow all rules in `docs/governance/coding-standards.md` (UTF-8 no BOM, LF for `.md`/`.yml`, CRLF for `.ps1`/`.psm1`/`.psd1`/`.ps1xml`, 4-space PowerShell indentation, PowerShell 5.1 & 7+ parity, zero PSScriptAnalyzer warnings).
   - Do **not** alter runtime logic of `PSAwake.psm1` beyond adding `.LINK` comment-based help entries.
   - Run the full local quality gate suite:
     ```powershell
     .\Invoke-Build.ps1 -Coverage -Verbosity Normal
     ```
     Ensure Manifest/XML validation, `PSScriptAnalyzer`, Pester tests, code coverage (`>= 85%`), and offline installer compilation all pass with zero warnings or errors.
   - Verify `Get-Help Start-Awake -Full`, `Get-Help Invoke-WithAwake -Full`, `Get-Help Get-AwakeStatus -Full`, and `Get-Help about_PSAwake` render cleanly after importing `.\PSAwake.psd1`.
   - Do **not** run `git commit`, `git push`, or `git tag` unless explicitly instructed.
````
