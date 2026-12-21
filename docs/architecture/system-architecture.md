# PSAwake — System & Software Architecture

## 1. System Context

`PSAwake` sits between interactive/automated PowerShell workloads and the Windows Power Manager. Rather than faking user input, it communicates directly with Win32 kernel and power-profile APIs via an inline C# P/Invoke boundary ([ADR-001](adr/ADR-001-win32-interop-over-synthetic-input.md)), while exposing an idiomatic PowerShell cmdlet surface, Extended Type System (ETS) metadata ([ADR-004](adr/ADR-004-ets-types-and-format-split.md)), native `Get-Help` topics, and a transactional offline distribution pipeline ([ADR-003](adr/ADR-003-single-quoted-installer-packaging.md)).

```mermaid
flowchart LR
    User["User / Script / CI Workload"]
    subgraph PS["PowerShell Session (5.1 Desktop or 7+ Core)"]
        Pub["Public Cmdlets\nStart-Awake | Invoke-WithAwake | Get-AwakeStatus"]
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
    Pub --> Core
    Pub --> ETS
    Core --> Seams
    Seams --> Cs
    Cs --> K32
    Cs --> Pwr
```

---

## 2. Module Runtime Architecture

The module is composed of five coordinated runtime/help files loaded via `PSAwake.psd1`:

| File | Architectural Role |
|---|---|
| `PSAwake.psd1` | Manifest declaring metadata (`v2.2.0`), `PowerShellVersion = '5.1'`, `CompatiblePSEditions = @('Desktop', 'Core')`, explicit exports (3 functions, 4 aliases), `TypesToProcess`, and `FormatsToProcess`. |
| `PSAwake.psm1` | Single-file script module partitioned into three `#region` blocks: `Private Helpers` (11 functions), `Public Functions` (3 functions), and `Aliases, Completers & Best-Effort Unload`. |
| `PSAwake.Types.ps1xml` | ETS definitions for `PSAwake.Status` (`AliasProperty`, `ScriptProperty`, `PropertySet`). |
| `PSAwake.Format.ps1xml` | Presentation layer defining `PSAwake.Status.TableView` (default) and `PSAwake.Status.ListView`. |
| `en-US/about_PSAwake.help.txt` | Native PowerShell conceptual help topic (`Get-Help about_PSAwake`). |

### Internal Layering Inside `PSAwake.psm1`

```mermaid
flowchart TB
    subgraph Public["Public API Layer (Exported)"]
        SA["Start-Awake (awake)"]
        IWA["Invoke-WithAwake (iawake)"]
        GAS["Get-AwakeStatus (awakestatus, gawake)"]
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

    subgraph Seams["Testability & OS Seam Layer"]
        IAI["Initialize-AwakeInterop"]
        IWS["Invoke-Win32SetExecutionState"]
        IWG["Invoke-Win32GetSystemExecutionState"]
        GAN["Get-AwakeNow"]
    end

    SA --> RAU
    SA --> FAD
    SA --> EAS
    SA --> XAS
    SA --> WAI
    SA --> GAN

    IWA --> RAF
    IWA --> EAS
    IWA --> XAS
    IWA --> WAI

    GAS --> IAI
    GAS --> IWG
    GAS --> GTS

    EAS --> IAI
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
        Iso["Isolated & { ... } Scope\n(irm | iex safe)"]
        Stg["Transactional .staging-* Dir\n(UTF-8 BOM + SHA-256 + Manifest Check)"]
        D51["Desktop 5.1 Module Dir\n(Atomic Swap + .backup-* Rollback)"]
        C7["Core 7+ Module Dir\n(Atomic Swap + .backup-* Rollback)"]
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

Local verification (`Invoke-Build.ps1`) and GitHub Actions (`.github\workflows\ci.yml` and `release.yml`) enforce identical quality gates. See [Test Strategy](../verification/test-strategy.md) and [Release Process](../governance/release-process.md) for operational details.

```mermaid
flowchart TB
    subgraph Local["Local Developer Workflow"]
        Hook[".githooks/pre-commit\nAuto-format staged PS files"]
        IB["Invoke-Build.ps1\nPre-Gates (-FixEncoding, -Format)\nGate 1: Manifest & XML\nGate 2: PSScriptAnalyzer (Isolated Runspace)\nGate 3: Pester 5+/6+ & >=85% Coverage\nGate 4: Build-PSAwakeInstaller.ps1"]
    end

    subgraph CI["GitHub Actions: ci.yml (push / PR / dispatch)"]
        L["Job: lint (pwsh, contents: read)\nNon-mutating format check\nManifest + PSScriptAnalyzer 1.25.0"]
        T7["Job: test (PowerShell 7)\nPester 6.3.0 | >=85% Cov\nUpload NUnit & JaCoCo"]
        T5["Job: test (Windows PS 5.1)\nPester 6.3.0 | >=85% Cov\nUpload NUnit & JaCoCo"]
        P["Job: package (pwsh)\nBuild Install-PSAwake.ps1\nSHA-256 + Smoke Test\nUpload Artifact (30d)"]
        L --> T7
        L --> T5
        T7 --> P
        T5 --> P
    end

    subgraph Rel["GitHub Actions: release.yml (tag v*)"]
        V7["Job: verify (PS 7 + Lint)\nTag == Manifest Version\nPSScriptAnalyzer 1.25.0 + Pester 6.3.0"]
        V5["Job: verify (Windows PS 5.1)\nTag == Manifest Version\nPester 6.3.0"]
        Pub["Job: publish (environment: release)\nBuild Installer + Zip (with en-US/)\nGenerate SHA256SUMS.txt\nExtract CHANGELOG.md\ngh release create/upload"]
        V7 --> Pub
        V5 --> Pub
    end

    Hook --> IB
```
