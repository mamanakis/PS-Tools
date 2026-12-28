# PSAwake — System & Software Architecture

## 1. System Context

`PSAwake` sits between interactive/automated PowerShell workloads and the Windows Power Manager. Rather than faking user input, it communicates directly with Win32 power, session, and process APIs via an inline C# P/Invoke boundary ([ADR-001](adr/ADR-001-win32-interop-over-synthetic-input.md)), while exposing an idiomatic PowerShell cmdlet surface, Extended Type System (ETS) metadata ([ADR-004](adr/ADR-004-ets-types-and-format-split.md)), native `Get-Help` topics, and a transactional offline distribution pipeline ([ADR-003](adr/ADR-003-single-quoted-installer-packaging.md)).

```mermaid
flowchart LR
    User["User / Script / CI Workload"]
    subgraph PS["PowerShell Session (5.1 Desktop or 7+ Core)"]
        Pub["Power management commands<br/>Start-Awake, Invoke-WithAwake, Get-AwakeStatus"]
        Export["Export-AwakeAgentSkills<br/>Optional workspace files"]
        ETS["ETS, Formatting & Help\nPSAwake.Types.ps1xml\nPSAwake.Format.ps1xml\nen-US/about_PSAwake.help.txt"]
        Core["State & Time Engine\nAwakeStacks | Resolve-AwakeUntil | Format-AwakeDuration"]
        Seams["Interop Mock Seams\nInitialize-AwakeInterop\nInvoke-Win32SetExecutionState\nInvoke-Win32GetSystemExecutionState"]
        Cs["Inline C# P/Invoke\nAwakeInteropV3.PowerManagement"]
    end
    subgraph OS["Windows OS"]
        K32["kernel32.dll\nSetThreadExecutionState\nOpenProcess / WaitForSingleObject"]
        Wts["wtsapi32.dll\nWTSQuerySessionInformationW"]
        Pwr["powrprof.dll\nCallNtPowerInformation"]
    end

    User --> Pub
    User --> Export
    Pub --> Core
    Pub --> ETS
    Core --> Seams
    Seams --> Cs
    Cs --> K32
    Cs --> Wts
    Cs --> Pwr
```

---

## 2. Module Runtime Architecture

The module ships with six runtime/help files. Importing `PSAwake.psd1` loads the script module and registers the XML type and format definitions; `Get-Help about_PSAwake` reads the conceptual help topic. See the [PowerShell file map](detailed-design.md#powershell-file-relationships) for the wrappers, tests, and packaging inputs.

| File | Architectural Role |
|---|---|
| [`PSAwake.psd1`](../../PSAwake.psd1) | Authoritative module manifest: version, supported PowerShell editions, explicit exported commands and aliases, and type and format definitions to load. |
| `PSAwake.psm1` | Single-file script module partitioned into three `#region` blocks: `Private Helpers`, `Public Functions` (including helpers used by agent export), and `Aliases, Completers & Best-Effort Unload`. |
| [`PSAwake.Worker.ps1`](../../PSAwake.Worker.ps1) | Internal entry point for detached requests. Imports the colocated module and dispatches the request in a separate, same-edition PowerShell process. |
| `PSAwake.Types.ps1xml` | ETS definitions for `PSAwake.Status` and `PSAwake.AgentSkillsExport`, including aliases and computed properties. |
| `PSAwake.Format.ps1xml` | Views for `PSAwake.Status`, `PSAwake.Request`, and `PSAwake.AgentSkillsExport`. |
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
        Restore["Restore-AwakeNativeState"]
        Display["Invoke-AwakeDisplayUpdate"]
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
        GAN["Get-AwakeNow / Get-AwakeMonotonicTime"]
        Session["Get-AwakeSessionLockState"]
        Process["Open-AwakeProcessHandle / Test-AwakeProcessExited"]
    end

    SA --> IAI
    SA --> RAU
    SA --> FAD
    SA --> EAS
    SA --> XAS
    SA --> WAI
    SA --> GAN
    SA --> Session
    SA --> Process
    SA --> Display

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
    XAS --> Restore
    XAS --> GTS
    Display --> IWS
    Display --> GTS
    OR --> GTS
    OR --> Restore
    Restore --> IWS
    GTS --> STK
```

---

Brokered launches add a session-local discovery and picker layer behind `Invoke-WithAwake`, while preserving the existing thread stack and native wait seam. See [ADR-005](adr/ADR-005-brokered-launch-tracking.md).

## 3. Composable Per-Thread Lock Stack & Flag-Merging Lifecycle

Windows `SetThreadExecutionState` overwrites the calling OS thread's execution flags on every call. To support nested `Invoke-WithAwake` invocations on the same thread, isolate concurrent runspaces ([ADR-002](adr/ADR-002-thread-local-lock-stacks.md)), and coexist with external callers sharing the thread, `PSAwake` maintains `$script:AwakeStacks` (`ConcurrentDictionary<int, Stack<object>>` keyed by `CurrentManagedThreadId` via `Get-AwakeThreadStack`). It merges flags on entry, verifies thread and frame ownership on exit, and restores the saved prior flags before removing frames. The diagram shows successful restoration; each restore can retry once if the initial call fails. If both attempts fail, the frame remains pending and `Get-AwakeStatus` reports `Restore pending` on that thread. An outer cleanup may unwind past completed children with pending restores, but not past live children. A later acquisition on the same thread attempts to recover pending cleanup first.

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

    Inner->>Stack: Verify Frame2 ownership (finally)
    Inner->>Win32: Set(0x80000003) [Restore Frame2.Prev]
    Win32-->>Inner: Restore succeeded
    Inner->>Stack: Pop Frame2
    Note over Outer: Outer DisplayOn lock remains intact

    Outer->>Stack: Verify Frame1 ownership (finally)
    Outer->>Win32: Set(0x80000000) [Restore Frame1.Prev]
    Win32-->>Outer: Restore succeeded
    Outer->>Stack: Pop Frame1 and remove empty thread entry
    Outer-->>Caller: Return workload output / rethrow exception
```

### External Pre-Existing Thread Flag Merge (Empty Thread Stack Case)

If acquisition reveals additional supported flags already set on the calling thread, `Enter-AwakeState` reapplies the merged mask. For example, a system-only request (`0x80000001`) over a pre-existing display-only request (`0x80000002`) leads to `0x80000003`, with `0x80000002` saved for restoration. If the merge call fails, acquisition attempts to roll back and throws `MergeExecutionStateFailed`. If rollback also fails, it retains a pending recovery frame.

### Lock-aware display and process-bound requests

`Start-Awake -AllowDisplayOffWhileLocked` queries the current Windows session at acquisition and during the wait (normally about once a second in the foreground; the detached timer caps individual waits at 500 ms). On a lock or unlock transition, it updates the effective display mask on the owner thread only if the mask has changed, without dropping inherited flags or its system request. The loop checks for expiry before reapplying display. If a session-state query temporarily fails, it retains the last known state.

`Start-Awake -ProcessId` opens a handle with wait-only access before acquiring a wake request. It polls that handle rather than looking up the PID again, so an exit and subsequent PID reuse do not extend the request. On exit or cancellation, it attempts prior-state restoration and disposes the handle; it does not terminate the target. See [ADR-002](adr/ADR-002-thread-local-lock-stacks.md) for retry and pending recovery.

### Detached ownership and request inspection

With `-Background`, the same-edition worker acquires and restores its own thread's wake state. The initiating shell gets a request snapshot after readiness, not a transferable native wake lock. `Get-AwakeStatus -Requests` and `Stop-Awake` use session-scoped records independently of the existing calling-thread summary and native OS flags. Normal console closure, child-process restrictions, and shared PID behavior are described in [ADR-006](adr/ADR-006-detached-awake-requests.md).

---

## 4. Time, Timezone & DST Resolution Architecture

Fixed durations run against a monotonic clock starting at acquisition; a wall-clock change does not alter the elapsed duration. `-Until` instead tracks an absolute wall-clock deadline. `Resolve-AwakeUntil` normalizes those inputs into a `[datetimeoffset]` anchored to an injectable `$Now` and `$TimeZone`:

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

`Build-PSAwakeInstaller.ps1` acts as a zero-dependency compiler that packages the six runtime and help files listed in `PSAwake.psd1` `FileList` into a single, human-readable, SHA-256-verified script (`dist\Install-PSAwake.ps1`).

```mermaid
flowchart LR
    subgraph Source["Repository Source Files (6)"]
        F1["PSAwake.psd1"]
        F2["PSAwake.psm1"]
        F3["PSAwake.Types.ps1xml"]
        F4["PSAwake.Format.ps1xml"]
        F5["en-US/about_PSAwake.help.txt"]
        F6["PSAwake.Worker.ps1"]
    end

    subgraph Compiler["Build-PSAwakeInstaller.ps1"]
        V1["Pre-Flight Validation\nManifest + XML + AST"]
        H1["CRLF Normalize &\nUTF-8 BOM SHA-256"]
        E1["Single-Quote Escape\n& Template Assembly"]
        V2["Output AST Validation"]
    end

    Art["dist/Install-PSAwake.ps1\n(UTF-8 with BOM, Self-Contained)"]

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

[`Invoke-Build.ps1`](../../Invoke-Build.ps1), [`ci.yml`](../../.github/workflows/ci.yml), and [`release.yml`](../../.github/workflows/release.yml) share verification tools but serve different purposes. The local build validates the manifest and XML and can enforce coverage with `-Coverage`; CI enforces the coverage threshold on both PowerShell editions. The release workflow builds the tagged installer and ZIP once, verifies that exact artifact on both PowerShell editions, and rechecks the hashes before signing and publishing without a rebuild. PR and release jobs call the same read-only format and test gates used locally. A push to `main` may reuse a trusted exact-match Pester receipt per engine under the optional [CI evidence policy](../governance/contributor-workflow.md#pester-evidence-reuse-on-pushes-to-main); PRs, manual CI, and releases test fresh. The pre-commit hook reads staged source and settings from the index without writing or re-staging files.

```mermaid
flowchart TB
    subgraph Local["Local developer workflow"]
        Hook[".githooks/pre-commit<br/>Check staged PowerShell without writing"]
        Rules["PSScriptAnalyzerSettings.psd1"]
        Build["Invoke-Build.ps1<br/>Manifest and XML → lint → Pester → installer build"]
        Hook -->|formatter settings| Rules
        Build -->|lint and format settings| Rules
    end

    subgraph CI["ci.yml: push, PR, merge queue, or manual"]
        Lint["lint<br/>Read-only format check, manifest, PSScriptAnalyzer"]
        Test["test: PowerShell 7 and Windows PowerShell 5.1<br/>Pester and 85% coverage threshold<br/>Fresh: require both reports before recording evidence; reuse: link originating job"]
        Package["package<br/>Build and smoke-test the offline installer<br/>Upload installer and its SHA-256 hash"]
        Accept["installer-acceptance: Core and Desktop<br/>Exact CI artifact; lifecycle and native tests"]
        Security["Trivy, zizmor, Pinact<br/>Shared security gate"]
        Fixtures["security-fixtures: Ubuntu<br/>Offline Trivy staging and gate tests"]
        Report["PSAwake Required<br/>Consolidated report; CI and security must pass"]
        Package --> Accept
        Lint --> Report
        Test --> Report
        Package --> Report
        Accept --> Report
        Security --> Report
        Fixtures --> Report
    end

    subgraph Release["release.yml: v* tags or manual verification rehearsal"]
        ReleaseBuild["build<br/>Check version; build installer and stage its runtime for the ZIP; record artifact ID and SHA-256"]
        Verify["verify<br/>PowerShell 5.1 and 7: Pester and coverage, asset hashes and runtime byte parity, installer lifecycle and native wake-lock tests"]
        Publish["publish: tag push and release environment only<br/>Recheck the same files; sign the checksum manifest; create release"]
        ReleaseSecurity["Shared security gate<br/>Scans the tagged or rehearsed SHA"]
        ReleaseBuild --> Verify --> Publish
        ReleaseSecurity --> Publish
    end
```

### Security Gates and Action Updates

Both `ci.yml` and `release.yml` call [`security.yml`](../../.github/workflows/security.yml) in parallel with Windows verification. Its three Ubuntu scanners use `contents: read` and check out the event SHA. They can also be dispatched individually. `PSAwake Required` and release publishing both require a successful gate. Dependabot is separately scheduled by GitHub.

```mermaid
flowchart TB
    Events["PSAwake CI and PSAwake Release"]
    subgraph Scans["Shared security gate"]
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
| [`trivy.yaml`](../../.github/workflows/trivy.yaml) | Stages committed Git blobs from HEAD without checkout/archive filters or following symlinks. Reports counts only and fails on findings or scan/report failures. |
| [`zizmor.yml`](../../.github/workflows/zizmor.yml) | Audits Actions and Dependabot configuration, including online audits. Reports through GitHub Actions annotations without uploading to GitHub Advanced Security. Failing findings or execution errors block the gate. |
| [`pinact.yml`](../../.github/workflows/pinact.yml) | Requires SHA pins and version verification. Reports the 14-day minimum age in a separate advisory step; neither step rewrites, commits, or pushes. |
| [`dependabot.yml`](../../.github/dependabot.yml) | Proposes routine GitHub Actions version updates with a 14-day cooldown. It does not delay security updates or update the separately downloaded Trivy binary. |

None of these tools is installed with PSAwake. For triage, manual runs, and reviewing update PRs, see [Release Process](../governance/release-process.md#4-security-gates-and-action-update-review) and [Test Strategy](../verification/test-strategy.md#6-security-workflow-verification).
