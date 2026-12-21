# PSAwake — System & Software Architecture

## 1. System Context

`PSAwake` sits between interactive/automated PowerShell workloads and the Windows Power Manager. Rather than faking user input, it communicates directly with Win32 kernel and power-profile APIs via an inline C# P/Invoke boundary ([ADR-001](adr/ADR-001-win32-interop-over-synthetic-input.md)), while exposing an idiomatic PowerShell cmdlet surface, Extended Type System (ETS) metadata ([ADR-004](adr/ADR-004-ets-types-and-format-split.md)), native `Get-Help` topics, and a transactional offline distribution pipeline ([ADR-003](adr/ADR-003-single-quoted-installer-packaging.md)).

```mermaid
flowchart LR
    User["User / Script / CI Workload"]
    subgraph PS["PowerShell Session (5.1 Desktop or 7+ Core)"]
        Pub["Power management commands<br/>Start-Awake, Invoke-WithAwake, Get-AwakeStatus"]
        Export["Export-AwakeAgentSkills<br/>Optional workspace files"]
        ETS["ETS, Formatting & Help\nPSAwake.Types.ps1xml\nPSAwake.Format.ps1xml\nen-US/about_PSAwake.help.txt"]
        Core["State & Time Engine\nAwakeStacks | Resolve-AwakeUntil | Format-AwakeDuration"]
        Seams["Interop Mock Seams\nInitialize-AwakeInterop\nInvoke-Win32SetExecutionState\nInvoke-Win32GetSystemExecutionState"]
        Cs["Inline C# P/Invoke\nAwakeInterop.PowerManagement"]
    end
    subgraph OS["Windows OS"]
        K32["kernel32.dll\nSetThreadExecutionState"]
        Pwr["powrprof.dll\nCallNtPowerInformation"]
    end

    User --> Pub
    User --> Export
    Pub --> Core
    Pub --> ETS
    Core --> Seams
    Seams --> Cs
    Cs --> K32
    Cs --> Pwr
```

---

## 2. Module Runtime Architecture

The module ships with five runtime/help files. Importing `PSAwake.psd1` loads the script module and registers the XML type and format definitions; `Get-Help about_PSAwake` reads the conceptual help topic. See the [PowerShell file map](detailed-design.md#powershell-file-relationships) for the wrappers, tests, and packaging inputs.

| File | Architectural Role |
|---|---|
| `PSAwake.psd1` | Manifest declaring metadata (`v2.4.0`), `PowerShellVersion = '5.1'`, `CompatiblePSEditions = @('Desktop', 'Core')`, explicit exports (4 functions, 4 aliases), `TypesToProcess`, and `FormatsToProcess`. |
| `PSAwake.psm1` | Single-file script module partitioned into three `#region` blocks: `Private Helpers` (12 functions), `Public Functions` (4 functions), and `Aliases, Completers & Best-Effort Unload`. |
| `PSAwake.Types.ps1xml` | ETS definitions for `PSAwake.Status` and `PSAwake.AgentSkillsExport`, including aliases and computed properties. |
| `PSAwake.Format.ps1xml` | Table and list views for `PSAwake.Status` and `PSAwake.AgentSkillsExport`. |
| `en-US/about_PSAwake.help.txt` | Native PowerShell conceptual help topic (`Get-Help about_PSAwake`). |

### Internal Layering Inside `PSAwake.psm1`

```mermaid
flowchart TB
    subgraph Public["Public API Layer (Exported)"]
        SA["Start-Awake (awake)"]
        IWA["Invoke-WithAwake (iawake)"]
        GAS["Get-AwakeStatus (awakestatus, gawake)"]
        EASkills["Export-AwakeAgentSkills"]
    end

    subgraph UX["Interactive UX & Lifecycle"]
        AC["Register-ArgumentCompleter\n(-Minutes, -Hours, -Until, -FilePath)"]
        OR["Module.OnRemove\n(Per-Thread Best-Effort Restore)"]
    end

    subgraph Domain["Domain & State Management Layer"]
        EAS["Enter-AwakeState"]
        XAS["Exit-AwakeState"]
        GTS["Get-AwakeThreadStack"]
        RAU["Resolve-AwakeUntil"]
        RAF["Resolve-AwakeFilePath"]
        FAD["Format-AwakeDuration"]
        WAI["Write-AwakeInfo"]
        STK[("$script:AwakeStacks\nConcurrentDictionary&lt;int, Stack&gt;")]
    end

    subgraph Workspace["Agent Workspace Export"]
        Templates["Get-AwakeAgentSkillTemplate"]
        AgentFiles["AGENTS.md, CLAUDE.md,<br/>.agents/skills/keep-alive/SKILL.md"]
    end

    subgraph Seams["Testability & OS Seam Layer"]
        IAI["Initialize-AwakeInterop"]
        IWS["Invoke-Win32SetExecutionState"]
        IWG["Invoke-Win32GetSystemExecutionState"]
        GAN["Get-AwakeNow"]
    end

    SA --> IAI
    SA --> RAU
    SA --> FAD
    SA --> EAS
    SA --> XAS
    SA --> WAI
    SA --> GAN

    IWA --> IAI
    IWA --> RAF
    IWA --> EAS
    IWA --> XAS
    IWA --> WAI

    GAS --> IAI
    GAS --> IWG
    GAS --> GTS

    EASkills --> Templates
    EASkills -->|writes or cleans| AgentFiles
    EASkills --> WAI

    EAS --> IWS
    EAS --> GTS
    XAS --> IWS
    XAS --> GTS
    OR --> GTS
    OR --> IWS
    GTS --> STK
```

---

## 3. Composable Per-Thread Lock Stack & Flag-Merging Lifecycle

Windows `SetThreadExecutionState` overwrites the calling OS thread's execution flags on every call. To support nested `Invoke-WithAwake` invocations on the same thread, isolate concurrent runspaces ([ADR-002](adr/ADR-002-thread-local-lock-stacks.md)), and coexist with external callers sharing the thread, `PSAwake` maintains `$script:AwakeStacks` (`ConcurrentDictionary<int, Stack<object>>` keyed by `CurrentManagedThreadId` via `Get-AwakeThreadStack`). It applies bitwise-OR flag merging on entry, enforces thread/frame-token ownership on exit, and restores the exact `PreviousRawState`.

```mermaid
sequenceDiagram
    participant Caller
    participant Outer as Invoke-WithAwake (-DisplayOn)
    participant Inner as Invoke-WithAwake (SystemOnly)
    participant Stack as $script:AwakeStacks[ThreadId]
    participant Win32 as kernel32!SetThreadExecutionState

    Caller->>Outer: Enter (-DisplayOn)
    Outer->>Win32: Set(0x80000003) [Continuous|System|Display]
    Win32-->>Outer: Previous = 0x80000000 (Continuous)
    Outer->>Stack: Push Frame1 (Id, Tid, Prev=0x80000000, Eff=0x80000003)

    Outer->>Inner: Enter (SystemOnly)
    Inner->>Stack: Peek Frame1 (Eff=0x80000003)
    Note over Inner: Bitwise OR preserves DisplayRequired (0x80000003)
    Inner->>Win32: Set(0x80000003)
    Win32-->>Inner: Previous = 0x80000003
    Inner->>Stack: Push Frame2 (Id, Tid, Prev=0x80000003, Eff=0x80000003)

    Inner->>Stack: Verify Frame2 Ownership & Pop (finally)
    Inner->>Win32: Set(0x80000003) [Restore Frame2.Prev]
    Note over Outer: Outer DisplayOn lock remains intact

    Outer->>Stack: Verify Frame1 Ownership & Pop (finally)
    Outer->>Win32: Set(0x80000000) [Restore Frame1.Prev]
    Outer-->>Caller: Return workload output / rethrow exception
```

### External Pre-Existing Thread Flag Merge (Empty Thread Stack Case)

When the current thread's stack is empty and a caller requests `SystemOnly` (`0x80000001`), if `SetThreadExecutionState` returns a stronger pre-existing state such as `0x80000002` (`ES_CONTINUOUS | ES_DISPLAY_REQUIRED`), `Enter-AwakeState` immediately issues a second call with `0x80000003` (`requested | previous`) so the external display lock is never downgraded, while recording `PreviousRawState = 0x80000002` for clean restoration on exit. If that second merge call returns `0`, `Enter-AwakeState` performs a best-effort rollback to `PreviousRawState` before throwing `MergeExecutionStateFailed`.

---

## 4. Time, Timezone & DST Resolution Architecture

`Resolve-AwakeUntil` normalizes all `-Until` inputs into an unambiguous `[datetimeoffset]` anchored to an injectable `$Now` and `$TimeZone`:

```mermaid
flowchart TD
    In["Input: -Until [string], -Now [datetimeoffset], -TimeZone [TimeZoneInfo]"]
    Parse{"Has explicit ISO-8601\noffset (Z or +/-HH:mm)?"}
    Iso["ParseExact / DateTimeOffset\nInvariantCulture"]
    FullOrTime{"Time-only string\n(e.g. '17:00', '5:30 PM')?"}
    TimeOnly["Convert $Now to Target TimeZone\nCombine Local Date + WallClock"]
    Roll{"Target <= $Now?"}
    AddDay["Add 1 Calendar Day\n(Wall-Clock Preserved)"]
    FullLocal["Parse Full Local Date/Time\n(Invariant & CurrentCulture)"]
    DstCheck{"TimeZone.IsInvalidTime\n(Spring-Forward Gap)?"}
    ErrDst["Throw InvalidDstUntilTime"]
    PastCheck{"Instant <= $Now?"}
    ErrPast["Throw PastUntilTimestamp"]
    ErrFmt["Throw InvalidUntilFormat"]
    Out["Return [datetimeoffset] in Target TimeZone"]

    In --> Parse
    Parse -- Yes --> Iso
    Iso -- Valid --> PastCheck
    Iso -- Invalid --> ErrFmt
    Parse -- No --> FullOrTime
    FullOrTime -- Yes --> TimeOnly
    TimeOnly --> Roll
    Roll -- Yes --> AddDay --> DstCheck
    Roll -- No --> DstCheck
    FullOrTime -- No --> FullLocal
    FullLocal -- Valid --> DstCheck
    FullLocal -- Invalid --> ErrFmt
    DstCheck -- Yes --> ErrDst
    DstCheck -- No --> PastCheck
    PastCheck -- Yes --> ErrPast
    PastCheck -- No --> Out
```

---

## 5. Offline Installer Architecture

`Build-PSAwakeInstaller.ps1` acts as a zero-dependency compiler that packages the 5 module runtime and conceptual help files into a single, human-readable, SHA-256-verified script (`dist\Install-PSAwake.ps1`).

```mermaid
flowchart LR
    subgraph Source["Repository Source Files (5)"]
        F1["PSAwake.psd1"]
        F2["PSAwake.psm1"]
        F3["PSAwake.Types.ps1xml"]
        F4["PSAwake.Format.ps1xml"]
        F5["en-US/about_PSAwake.help.txt"]
    end

    subgraph Compiler["Build-PSAwakeInstaller.ps1"]
        V1["Pre-Flight Validation\nManifest + XML + AST"]
        H1["CRLF Normalize &\nUTF-8 BOM SHA-256"]
        E1["Single-Quote Escape\n& Template Assembly"]
        V2["Output AST Validation"]
    end

    Art["dist/Install-PSAwake.ps1\n(UTF-8 No BOM, Self-Contained)"]

    subgraph Target["Target Windows Machine"]
        Iso["Isolated & { ... } Scope\n(installer variable isolation)"]
        Stg["Transactional .staging-* Dir\n(UTF-8 BOM + SHA-256 + Manifest Check)"]
        D51["Desktop 5.1 Module Dir\n(Staged Activation + .backup-* Rollback)"]
        C7["Core 7+ Module Dir\n(Staged Activation + .backup-* Rollback)"]
        Prof["$PROFILE Prompt Badge\n(Idempotent Marker Block)"]
    end

    Source --> V1 --> H1 --> E1 --> V2 --> Art
    Art --> Iso --> Stg
    Stg --> D51
    Stg --> C7
    Iso --> Prof
```

---

## 6. Local Build & CI/CD Pipeline Architecture

[`Invoke-Build.ps1`](../../Invoke-Build.ps1), [`ci.yml`](../../.github/workflows/ci.yml), and [`release.yml`](../../.github/workflows/release.yml) share verification tools but serve different purposes. The local build validates the manifest and XML and can enforce coverage with `-Coverage`; CI enforces the coverage threshold on both PowerShell editions. The release workflow builds the tagged installer and ZIP once, verifies that exact artifact on both PowerShell editions, and rechecks the hashes before signing and publishing without a rebuild. PR and release jobs call the same read-only format and test gates used locally. The pre-commit hook reads staged source and settings from the index without writing or re-staging files.

```mermaid
flowchart TB
    subgraph Local["Local developer workflow"]
        Hook[".githooks/pre-commit<br/>Check staged PowerShell without writing"]
        Rules["PSScriptAnalyzerSettings.psd1"]
        Build["Invoke-Build.ps1<br/>Manifest and XML → lint → Pester → installer build"]
        Hook -->|formatter settings| Rules
        Build -->|lint and format settings| Rules
    end

    subgraph CI["ci.yml: push to main or master, PRs to either, or manual"]
        Lint["lint<br/>Read-only format check, manifest, PSScriptAnalyzer"]
        Test["test: PowerShell 7 and Windows PowerShell 5.1<br/>Pester and 85% coverage threshold<br/>Upload test and coverage artifacts"]
        Package["package<br/>Build and smoke-test the offline installer<br/>Upload installer and its SHA-256 hash"]
        Lint --> Test --> Package
    end

    subgraph Release["release.yml: v* tags or manual verification rehearsal"]
        ReleaseBuild["build<br/>Check version; package installer and ZIP once; record artifact ID and SHA-256"]
        Verify["verify<br/>PowerShell 5.1 and 7: Pester and coverage, package hashes, installer lifecycle and native wake-lock tests"]
        Publish["publish: tag push and release environment only<br/>Recheck the same files; sign the checksum manifest; create release"]
        ReleaseBuild --> Verify --> Publish
    end
```

### Advisory Security Checks and Action Updates

The three security workflows use GitHub-hosted Ubuntu runners with `contents: read`. They run on pushes to `main` or `master`, pull requests targeting either branch, and manual dispatch. They are independent of `ci.yml` and `release.yml`: keep them out of required status checks during the advisory rollout. Dependabot is separately scheduled by GitHub, not a workflow run.

```mermaid
flowchart TB
    Events["Push to main or master<br/>PR to either branch, or manual dispatch"]
    subgraph Advisory["Independent advisory checks"]
        Trivy[".github/workflows/trivy.yaml<br/>Filesystem scan → Actions run summary"]
        Zizmor[".github/workflows/zizmor.yml<br/>CI security audit → check annotations"]
        Pinact[".github/workflows/pinact.yml<br/>Pin and age audit → Actions log"]
    end
    Events --> Trivy
    Events --> Zizmor
    Events --> Pinact

    Bot[".github/dependabot.yml<br/>Daily GitHub Actions version-update checks<br/>14-day cooldown for routine updates"]
    Bot -->|opens, does not merge| UpdatePr["Action version-update PR"]
    UpdatePr --> Review["Maintainer reviews the version and SHA"]
    UpdatePr -. uses the normal PR checks .-> Events
```

| File | Behavior |
|---|---|
| [`trivy.yaml`](../../.github/workflows/trivy.yaml) | Scans the tracked checkout archive for likely secrets only. Publishes an aggregate count, never filenames, matched text, or the raw report. Findings do not fail the job; scanner and reporting errors do. |
| [`zizmor.yml`](../../.github/workflows/zizmor.yml) | Audits Actions and Dependabot configuration, including online audits. Reports through GitHub Actions annotations without uploading to GitHub Advanced Security. Findings or execution errors can make the check fail. |
| [`pinact.yml`](../../.github/workflows/pinact.yml) | Checks full commit SHA pins, version comments against upstream tags, and a 14-day minimum age. Reports in the Actions log without rewriting files, committing, or pushing. Findings or execution errors can make the check fail. |
| [`dependabot.yml`](../../.github/dependabot.yml) | Proposes routine GitHub Actions version updates with a 14-day cooldown. It does not delay security updates or update the separately downloaded Trivy binary. |

None of these tools is installed with PSAwake. For triage, manual runs, and reviewing update PRs, see [Release Process](../governance/release-process.md#4-advisory-checks-and-action-update-review) and [Test Strategy](../verification/test-strategy.md#6-advisory-workflow-verification).
