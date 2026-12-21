#Requires -Version 5.1
Set-StrictMode -Version Latest

# Thread-local stacks of active wake-lock frames keyed by ManagedThreadId
$script:AwakeStacks = [System.Collections.Concurrent.ConcurrentDictionary[int, System.Collections.Generic.Stack[pscustomobject]]]::new()

#region Private Helpers

function Get-AwakeThreadStack {
    [CmdletBinding()]
    [OutputType([System.Collections.Generic.Stack[pscustomobject]])]
    param(
        [Parameter()]
        [switch]$Create
    )

    $threadId = [System.Environment]::CurrentManagedThreadId
    $existing = $null
    if ($script:AwakeStacks.TryGetValue($threadId, [ref]$existing)) {
        return ,$existing
    }

    if ($Create) {
        $newStack = [System.Collections.Generic.Stack[pscustomobject]]::new()
        $stack = $script:AwakeStacks.GetOrAdd($threadId, $newStack)
        return ,$stack
    }

    return $null
}

function Initialize-AwakeInterop {
    [CmdletBinding()]
    [OutputType([void])]
    param()

    if ($env:OS -ne 'Windows_NT') {
        $ex = [System.PlatformNotSupportedException]::new(
            'PSAwake requires a Windows operating system (kernel32.dll / powrprof.dll).'
        )
        throw [System.Management.Automation.ErrorRecord]::new(
            $ex, 'PlatformNotSupported', [System.Management.Automation.ErrorCategory]::NotImplemented, $env:OS
        )
    }

    if (-not ('AwakeInterop.PowerManagement' -as [type])) {
        $typeDef = @'
using System;
using System.Runtime.InteropServices;

namespace AwakeInterop {
    [Flags]
    public enum ExecutionState : uint {
        None            = 0x00000000,
        SystemRequired  = 0x00000001,
        DisplayRequired = 0x00000002,
        AwayMode        = 0x00000040,
        Continuous      = 0x80000000
    }

    public static class PowerManagement {
        [DllImport("kernel32.dll", SetLastError = true)]
        public static extern uint SetThreadExecutionState(ExecutionState esFlags);

        [DllImport("powrprof.dll")]
        public static extern uint CallNtPowerInformation(
            int InformationLevel,
            IntPtr lpInputBuffer,
            uint nInputBufferSize,
            out uint lpOutputBuffer,
            uint nOutputBufferSize
        );
    }
}
'@
        Add-Type -TypeDefinition $typeDef -ErrorAction Stop | Out-Null
    }
}

# Thin Win32 seams isolated for Pester mocking
function Invoke-Win32SetExecutionState {
    [CmdletBinding()]
    [OutputType([uint32])]
    param(
        [Parameter(Mandatory = $true)]
        [uint32]$RawFlags
    )
    return [AwakeInterop.PowerManagement]::SetThreadExecutionState([AwakeInterop.ExecutionState]$RawFlags)
}

function Invoke-Win32GetSystemExecutionState {
    [CmdletBinding()]
    [OutputType([uint32])]
    param()

    $sysFlags = [uint32]0
    # InformationLevel 16 = SystemExecutionState (unprivileged read; 0 = STATUS_SUCCESS)
    $ntStatus = [AwakeInterop.PowerManagement]::CallNtPowerInformation(16, [IntPtr]::Zero, 0, [ref]$sysFlags, 4)
    if ($ntStatus -ne 0) {
        return $null
    }
    return $sysFlags
}

function Get-AwakeNow {
    [CmdletBinding()]
    [OutputType([datetimeoffset])]
    param()
    return [datetimeoffset]::Now
}

function Format-AwakeDuration {
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true)]
        [timespan]$Duration,

        [Parameter()]
        [switch]$IncludeMilliseconds
    )

    if ($Duration -lt [timespan]::Zero) {
        $Duration = [timespan]::Zero
    }

    $inv = [System.Globalization.CultureInfo]::InvariantCulture
    $timePart = if ($IncludeMilliseconds) {
        [string]::Format($inv, '{0:hh\:mm\:ss\.ff}', $Duration)
    }
    else {
        [string]::Format($inv, '{0:hh\:mm\:ss}', $Duration)
    }

    if ($Duration.Days -ge 1) {
        return [string]::Format($inv, '{0}d {1}', $Duration.Days, $timePart)
    }

    return $timePart
}

function Resolve-AwakeUntil {
    [CmdletBinding()]
    [OutputType([datetimeoffset])]
    param(
        [Parameter(Mandatory = $true)]
        [string]$Until,

        [Parameter()]
        [datetimeoffset]$Now = (Get-AwakeNow),

        [Parameter()]
        [System.TimeZoneInfo]$TimeZone = [System.TimeZoneInfo]::Local
    )

    $inv = [System.Globalization.CultureInfo]::InvariantCulture
    $cur = [System.Globalization.CultureInfo]::CurrentCulture
    $trimmed = $Until.Trim()

    # Use explicit -TimeZone when supplied; otherwise align with $Now.Offset if it differs from host Local
    $effectiveTz = $TimeZone
    if (-not $PSBoundParameters.ContainsKey('TimeZone')) {
        $localOffsetAtNow = [System.TimeZoneInfo]::Local.GetUtcOffset($Now.DateTime)
        if ($Now.Offset -ne $localOffsetAtNow) {
            $effectiveTz = [System.TimeZoneInfo]::CreateCustomTimeZone(
                'PSAwakeOffset', $Now.Offset, 'PSAwakeOffset', 'PSAwakeOffset'
            )
        }
    }

    # Time-only pattern (e.g., "17:00", "00:00", "23:59:59", "5:30 PM", "5pm")
    $isTimeOnly = $trimmed -match '^\d{1,2}(:\d{2}(:\d{2}(\.\d+)?)?\s*([AaPp][Mm])?|\s*[AaPp][Mm])$'

    if ($isTimeOnly) {
        $parsedTime = [datetime]::MinValue
        $timeStyles = [System.Globalization.DateTimeStyles]::NoCurrentDateDefault
        $ok = $true
        if ($trimmed -match '(?i)[ap]m$' -and $trimmed -match '^(\d{1,2})') {
            $hourVal = [int]$Matches[1]
            if ($hourVal -lt 1 -or $hourVal -gt 12) {
                $ok = $false
            }
        }
        if ($ok) {
            $ok = [datetime]::TryParse($trimmed, $inv, $timeStyles, [ref]$parsedTime)
            if (-not $ok) {
                $ok = [datetime]::TryParse($trimmed, $cur, $timeStyles, [ref]$parsedTime)
            }
        }

        if (-not $ok) {
            $ex = [System.ArgumentException]::new("Cannot parse -Until value '$Until' as a valid local time or timestamp.")
            throw [System.Management.Automation.ErrorRecord]::new(
                $ex, 'InvalidUntilFormat', [System.Management.Automation.ErrorCategory]::InvalidArgument, $Until
            )
        }

        $timeOfDay = $parsedTime.TimeOfDay
        $targetZoneNow = [System.TimeZoneInfo]::ConvertTime($Now, $effectiveTz)
        $localCandidate = [datetime]::SpecifyKind($targetZoneNow.Date.Add($timeOfDay), [System.DateTimeKind]::Unspecified)

        if ($effectiveTz.IsInvalidTime($localCandidate)) {
            $ex = [System.ArgumentException]::new(
                "-Until time '$Until' falls inside a Daylight Saving Time spring-forward gap in '$($effectiveTz.Id)'."
            )
            throw [System.Management.Automation.ErrorRecord]::new(
                $ex, 'InvalidDstUntilTime', [System.Management.Automation.ErrorCategory]::InvalidArgument, $Until
            )
        }

        $candidateDto = [datetimeoffset]::new($localCandidate, $effectiveTz.GetUtcOffset($localCandidate))

        if ($candidateDto -le $Now) {
            $nextLocal = [datetime]::SpecifyKind($targetZoneNow.Date.AddDays(1).Add($timeOfDay), [System.DateTimeKind]::Unspecified)
            if ($effectiveTz.IsInvalidTime($nextLocal)) {
                $ex = [System.ArgumentException]::new(
                    "-Until time '$Until' falls inside a Daylight Saving Time spring-forward gap in '$($effectiveTz.Id)'."
                )
                throw [System.Management.Automation.ErrorRecord]::new(
                    $ex, 'InvalidDstUntilTime', [System.Management.Automation.ErrorCategory]::InvalidArgument, $Until
                )
            }
            $candidateDto = [datetimeoffset]::new($nextLocal, $effectiveTz.GetUtcOffset($nextLocal))
        }

        return $candidateDto
    }

    # Full date/time with explicit UTC ('Z') or numeric offset (+/-HH:mm)
    $hasExplicitOffset = $trimmed -match '(?i)(Z|[+-]\d{2}:?\d{2})$'
    if ($hasExplicitOffset) {
        $parsedDto = [datetimeoffset]::MinValue
        $dtoStyles = [System.Globalization.DateTimeStyles]::RoundtripKind
        $ok = [datetimeoffset]::TryParse($trimmed, $inv, $dtoStyles, [ref]$parsedDto)
        if (-not $ok) {
            $ex = [System.ArgumentException]::new("Cannot parse -Until value '$Until' as a valid local time or timestamp.")
            throw [System.Management.Automation.ErrorRecord]::new(
                $ex, 'InvalidUntilFormat', [System.Management.Automation.ErrorCategory]::InvalidArgument, $Until
            )
        }

        if ($parsedDto -le $Now) {
            $ex = [System.ArgumentOutOfRangeException]::new(
                'Until', $Until, "-Until timestamp '$Until' is in the past. Specify a future local date/time or a time-of-day string (e.g., '17:00')."
            )
            throw [System.Management.Automation.ErrorRecord]::new(
                $ex, 'PastUntilTimestamp', [System.Management.Automation.ErrorCategory]::InvalidArgument, $Until
            )
        }

        return $parsedDto.ToOffset($Now.Offset)
    }

    # Full date/time without explicit offset: prefer InvariantCulture for ISO YYYY-MM-DD prefixes
    $parsedDt = [datetime]::MinValue
    $dtStyles = [System.Globalization.DateTimeStyles]::None
    if ($trimmed -match '^\d{4}-\d{2}-\d{2}') {
        $ok = [datetime]::TryParse($trimmed, $inv, $dtStyles, [ref]$parsedDt)
        if (-not $ok) {
            $ok = [datetime]::TryParse($trimmed, $cur, $dtStyles, [ref]$parsedDt)
        }
    }
    else {
        $ok = [datetime]::TryParse($trimmed, $cur, $dtStyles, [ref]$parsedDt)
        if (-not $ok) {
            $ok = [datetime]::TryParse($trimmed, $inv, $dtStyles, [ref]$parsedDt)
        }
    }

    if (-not $ok) {
        $ex = [System.ArgumentException]::new("Cannot parse -Until value '$Until' as a valid local time or timestamp.")
        throw [System.Management.Automation.ErrorRecord]::new(
            $ex, 'InvalidUntilFormat', [System.Management.Automation.ErrorCategory]::InvalidArgument, $Until
        )
    }

    $unspecifiedDt = [datetime]::SpecifyKind($parsedDt, [System.DateTimeKind]::Unspecified)
    if ($effectiveTz.IsInvalidTime($unspecifiedDt)) {
        $ex = [System.ArgumentException]::new(
            "-Until timestamp '$Until' falls inside a Daylight Saving Time spring-forward gap in '$($effectiveTz.Id)'."
        )
        throw [System.Management.Automation.ErrorRecord]::new(
            $ex, 'InvalidDstUntilTime', [System.Management.Automation.ErrorCategory]::InvalidArgument, $Until
        )
    }

    $resolvedDto = [datetimeoffset]::new($unspecifiedDt, $effectiveTz.GetUtcOffset($unspecifiedDt))
    if ($resolvedDto -le $Now) {
        $ex = [System.ArgumentOutOfRangeException]::new(
            'Until', $Until, "-Until timestamp '$Until' is in the past. Specify a future local date/time or a time-of-day string (e.g., '17:00')."
        )
        throw [System.Management.Automation.ErrorRecord]::new(
            $ex, 'PastUntilTimestamp', [System.Management.Automation.ErrorCategory]::InvalidArgument, $Until
        )
    }

    return $resolvedDto
}

function Resolve-AwakeFilePath {
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true)]
        [string]$FilePath
    )

    if (-not (Test-Path -LiteralPath $FilePath)) {
        $ex = [System.IO.FileNotFoundException]::new("Cannot find script or executable file '$FilePath'.", $FilePath)
        throw [System.Management.Automation.ErrorRecord]::new(
            $ex, 'AwakeFileNotFound', [System.Management.Automation.ErrorCategory]::ObjectNotFound, $FilePath
        )
    }

    $item = Get-Item -LiteralPath $FilePath -ErrorAction Stop
    if ($item.PSIsContainer) {
        $ex = [System.ArgumentException]::new("Path '$FilePath' is a directory. Specify a .ps1, .cmd, .bat, .exe, or .com file.")
        throw [System.Management.Automation.ErrorRecord]::new(
            $ex, 'AwakePathIsDirectory', [System.Management.Automation.ErrorCategory]::InvalidArgument, $FilePath
        )
    }

    $allowedExtensions = @('.ps1', '.cmd', '.bat', '.exe', '.com')
    if ($item.Extension.ToLowerInvariant() -notin $allowedExtensions) {
        $ex = [System.ArgumentException]::new(
            "Unsupported file extension '$($item.Extension)'. Allowed extensions: $($allowedExtensions -join ', ')."
        )
        throw [System.Management.Automation.ErrorRecord]::new(
            $ex, 'UnsupportedFileExtension', [System.Management.Automation.ErrorCategory]::InvalidArgument, $FilePath
        )
    }

    return $item.FullName
}

function Write-AwakeInfo {
    [CmdletBinding()]
    [OutputType([void])]
    param(
        [Parameter(Mandatory = $true)]
        [string]$Message,

        [Parameter()]
        [bool]$Quiet = $false,

        [Parameter()]
        [bool]$RespectCallerPreference = $false
    )

    if ($Quiet) { return }

    if ($RespectCallerPreference) {
        Write-Information -MessageData $Message -Tags 'Awake'
    }
    else {
        Write-Information -MessageData $Message -Tags 'Awake' -InformationAction Continue
    }
}

function Enter-AwakeState {
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param (
        [Parameter()]
        [switch]$DisplayOn,

        [Parameter(Mandatory = $true)]
        [string]$SourceCommand,

        [Parameter()]
        [string]$OperationName = $null,

        [Parameter()]
        [Nullable[datetimeoffset]]$TargetEndTime = $null
    )

    # 0x80000001 = Continuous + SystemRequired | 0x80000003 = Continuous + SystemRequired + DisplayRequired
    $requestedFlags = if ($DisplayOn) { [uint32]2147483651 } else { [uint32]2147483649 }
    $currentThread = [System.Environment]::CurrentManagedThreadId
    $threadStack = Get-AwakeThreadStack -Create

    # Preserve stronger flags from any outer PSAwake frame on the current thread
    $effectiveFlags = $requestedFlags
    if ($threadStack.Count -gt 0) {
        $effectiveFlags = $effectiveFlags -bor $threadStack.Peek().EffectiveRawState
    }

    $previousRaw = Invoke-Win32SetExecutionState -RawFlags $effectiveFlags
    if ($previousRaw -eq 0) {
        $winEx = [System.ComponentModel.Win32Exception]::new(
            [System.Runtime.InteropServices.Marshal]::GetLastWin32Error(),
            'Failed to set Windows thread execution state via kernel32.dll.'
        )
        throw [System.Management.Automation.ErrorRecord]::new(
            $winEx, 'SetExecutionStateFailed', [System.Management.Automation.ErrorCategory]::InvalidOperation, $effectiveFlags
        )
    }

    # Preserve any pre-existing non-PSAwake continuous flags on this thread
    $preservedMask = $previousRaw -band [uint32]2147483715 # Continuous | System | Display | AwayMode
    if (($effectiveFlags -band $preservedMask) -ne $preservedMask) {
        $effectiveFlags = $effectiveFlags -bor $preservedMask
        $reapply = Invoke-Win32SetExecutionState -RawFlags $effectiveFlags
        if ($reapply -eq 0) {
            $mergeErrCode = [System.Runtime.InteropServices.Marshal]::GetLastWin32Error()
            $rollbackFlags = ([uint32]$previousRaw) -bor [uint32]2147483648
            $rollbackResult = Invoke-Win32SetExecutionState -RawFlags $rollbackFlags
            $errMessage = 'Failed to merge existing Windows thread execution state flags.'
            if ($rollbackResult -eq 0) {
                $errMessage = "$errMessage Best-effort rollback to prior state (0x$($rollbackFlags.ToString('X8'))) also failed."
            }
            $winEx = [System.ComponentModel.Win32Exception]::new($mergeErrCode, $errMessage)
            throw [System.Management.Automation.ErrorRecord]::new(
                $winEx, 'MergeExecutionStateFailed', [System.Management.Automation.ErrorCategory]::InvalidOperation, $effectiveFlags
            )
        }
    }

    $nowDto = Get-AwakeNow
    $targetLocal = if ($null -ne $TargetEndTime) { $TargetEndTime.LocalDateTime } else { $null }
    $targetUtc = if ($null -ne $TargetEndTime) { $TargetEndTime.UtcDateTime } else { $null }

    $isDisplayEffective = [bool]($effectiveFlags -band 0x00000002)
    $frame = [PSCustomObject]@{
        Id                = [guid]::NewGuid()
        ThreadId          = $currentThread
        PreviousRawState  = $previousRaw
        EffectiveRawState = $effectiveFlags
        DisplayOn         = $isDisplayEffective
        Mode              = if ($isDisplayEffective) { 'System + Display' } else { 'SystemOnly' }
        SourceCommand     = $SourceCommand
        OperationName     = $OperationName
        StartedAt         = $nowDto.LocalDateTime
        StartedAtUtc      = $nowDto.UtcDateTime
        TargetEndTime     = $targetLocal
        TargetEndTimeUtc  = $targetUtc
    }

    $threadStack.Push($frame)
    return $frame
}

function Exit-AwakeState {
    [CmdletBinding()]
    [OutputType([void])]
    param (
        [Parameter(Mandatory = $true)]
        [pscustomobject]$Frame
    )

    $currentThread = [System.Environment]::CurrentManagedThreadId
    if ($Frame.ThreadId -ne $currentThread) {
        $ex = [System.InvalidOperationException]::new(
            "Cannot exit wake-lock frame '$($Frame.Id)' from thread $currentThread; frame is owned by thread $($Frame.ThreadId)."
        )
        throw [System.Management.Automation.ErrorRecord]::new(
            $ex, 'CrossThreadAwakeExit', [System.Management.Automation.ErrorCategory]::InvalidOperation, $Frame
        )
    }

    $threadStack = Get-AwakeThreadStack
    if ($null -eq $threadStack -or $threadStack.Count -eq 0 -or $threadStack.Peek().Id -ne $Frame.Id) {
        $ex = [System.InvalidOperationException]::new(
            "Cannot exit wake-lock frame '$($Frame.Id)' because it is not the active top frame on thread $currentThread."
        )
        throw [System.Management.Automation.ErrorRecord]::new(
            $ex, 'InvalidAwakeFrameOwnership', [System.Management.Automation.ErrorCategory]::InvalidOperation, $Frame
        )
    }

    [void]$threadStack.Pop()
    if ($threadStack.Count -eq 0) {
        $removed = $null
        [void]$script:AwakeStacks.TryRemove($currentThread, [ref]$removed)
    }

    # Restore exact prior continuous state (ensuring ES_CONTINUOUS bit 0x80000000 is present)
    $restoreFlags = ([uint32]$Frame.PreviousRawState) -bor [uint32]2147483648
    $result = Invoke-Win32SetExecutionState -RawFlags $restoreFlags
    if ($result -eq 0) {
        $winEx = [System.ComponentModel.Win32Exception]::new(
            [System.Runtime.InteropServices.Marshal]::GetLastWin32Error(),
            'Failed to restore prior Windows thread execution state via kernel32.dll.'
        )
        throw [System.Management.Automation.ErrorRecord]::new(
            $winEx, 'RestoreExecutionStateFailed', [System.Management.Automation.ErrorCategory]::InvalidOperation, $restoreFlags
        )
    }
}

function Get-AwakeAgentSkillTemplate {
    [CmdletBinding()]
    [OutputType([System.Collections.Specialized.OrderedDictionary])]
    param()

    $agentsContent = @'
# PSAwake Agent Rules & Context Directory

Welcome! This is **PSAwake** (v2.3.0), a lightweight, zero-dependency, pure-PowerShell utility that uses official Windows Power Management APIs (`kernel32.dll` and `powrprof.dll`) to prevent idle system sleep and display power-offs.

## __ICON_TOOLS__ Tech Stack & Platform Constraints
- **Platform:** Windows ONLY (`$env:OS -eq 'Windows_NT'`). On non-Windows OS, fail-fast with `PlatformNotSupported`.
- **PowerShell Versions:** 100% feature parity and compatibility required for both:
  1. **Windows PowerShell 5.1 (Desktop)** (`.NET Framework 4.x`)
  2. **PowerShell 7+ (Core)** (`.NET 6/8+`)
- **Syntax Compatibility Rules:** 
  - Do NOT use PowerShell 7-only syntax (e.g., no ternary operators `?:`, no null-coalescing `??`, no pipeline chains `&&` / `||`).
  - Keep everything compatible with 5.1 Desktop.
- **Dependencies:** **Zero external runtime dependencies** (no NuGet, no external binaries). Only inline C# interop loaded lazily via `Add-Type`.

## __ICON_FOLDER__ Repository Layout
- `PSAwake.psd1` / `PSAwake.psm1`: Primary module manifest and script module.
- `PSAwake.Types.ps1xml` / `PSAwake.Format.ps1xml`: ETS computed properties and CLI presentation views.
- `PSAwake.Tests.ps1`: Full Pester test suite (14 `Describe` blocks).
- `Build-PSAwakeInstaller.ps1`: Compiles the offline, self-contained `dist\Install-PSAwake.ps1` installer.
- `Invoke-Build.ps1`: Local build gate orchestrator (Linter, Manifest check, Pester runner, Coverage check, Installer build).
- `docs/`: Comprehensive V-model architecture, detailed design, requirements, and operations documentation.
- `en-US/about_PSAwake.help.txt`: Native conceptual help file.

## __ICON_SIREN__ Guidelines & Rules of Engagement

### ALWAYS:
- Run `.\Invoke-Build.ps1 -Format` to ensure files adhere to the strict formatting settings in `PSScriptAnalyzerSettings.psd1`.
- Run Pester tests and enforce the **coverage gate (>= 85%)** using:
  ```powershell
  .\Invoke-Build.ps1 -Coverage -ShowMissed
  ```
- Ensure file encodings align with `.gitattributes` and `.editorconfig`:
  - UTF-8 (no BOM), **CRLF** for `.ps1`, `.psm1`, `.psd1`, and `.ps1xml`.
  - UTF-8 (no BOM), **LF** for `.md`, YAML, and help `.txt` files.
- Put `$null` on the left of comparison operators (e.g., `$null -ne $variable`).
- Log diagnostic messages to **Stream 6 (Write-Information)** via `Write-AwakeInfo`, respecting the `-Quiet` flag. Do NOT use `Write-Host` within runtime commands.

### ASK FIRST:
- Making changes to the underlying Win32 state-merging, thread-local lock stack structure (`$script:AwakeStacks`), or P/Invoke signatures.
- Modifying default XML types or format views.

### NEVER:
- Use synthetic inputs like `SendKeys` or mouse jigglers.
- Modify the global `$ErrorActionPreference` or write properties to automatic variables like `$global:LASTEXITCODE` (use return-object models instead).
- Expose raw scriptblocks or passwords in transcripts.

## __ICON_CRANE__ Common Developer Workflows

### Running Quality Gates Locally:
```powershell
# Format, check linting, run tests, compile installer
.\Invoke-Build.ps1 -FixEncoding -Format -Coverage -Verbosity Normal
```

### Compiling and Testing the Offline Installer:
```powershell
# Compile the installer
.\Build-PSAwakeInstaller.ps1
# Preview sandboxed installation
.\dist\Install-PSAwake.ps1 -AddPromptBadge -WhatIf
```
'@

    $claudeContent = @'
# Claude Code Guidelines - PSAwake

This project is a Windows API-based sleep prevention module compatible with Windows PowerShell 5.1 and PowerShell 7+.

## Build and Validation Commands
- **Run build gate (Lint, format, tests, coverage):** `powershell -ExecutionPolicy Bypass -File .\Invoke-Build.ps1 -Coverage`
- **Format files:** `powershell -ExecutionPolicy Bypass -File .\Invoke-Build.ps1 -Format`
- **Build installer:** `powershell -ExecutionPolicy Bypass -File .\Build-PSAwakeInstaller.ps1`

## Style & Code Structure
- **Windows Only:** Use `[Runtime.InteropServices.OSPlatform]::Windows` or check `$env:OS` to ensure OS compliance.
- **PS 5.1 Parity:** Do not write modern C# or PS7 language features (no ternary, null-coalescing, switch-file, or parallel pipelines).
- **P/Invoke:** All C# Interop must be declared using `Add-Type` dynamically inside helper functions to preserve clean import state.
- **Output:** Avoid `Write-Host` or `Write-Output` for internal logging. Always route debugging and execution trace data through `Write-Information` (Stream 6) via `Write-AwakeInfo`.
- **Comparisons:** Always put `$null` on the left of comparisons: `$null -eq $Var`.
- **Line Endings:** Scripts (`.ps1`, `.psm1`, `.psd1`, `.ps1xml`) must be saved with **CRLF** line endings. Document files (`.md`, `.txt`) must be saved with **LF** line endings.
- **Error Action:** Do not override `$ErrorActionPreference` globally; use local `-ErrorAction` parameters.
'@

    $skillContent = @'
# Skill: Long-Running Keep-Alive (via PSAwake)

This skill enables an AI agent to protect long-running background tasks, integration tests, or compilation loops from being interrupted by Windows idle-sleep or screen timeouts on the developer's host machine.

## __ICON_BULB__ Description
This skill leverages the repository's native `PSAwake` keep-alive engine to temporarily acquire a Win32 thread-local wake lock for the duration of an executed scriptblock or process command.

## __ICON_TARGET__ When to Use
- When you are commanded to run heavy tasks (e.g., `.\Invoke-Build.ps1 -Coverage` or complex Terraform deployments) that will take more than 2-3 minutes to execute.
- When running unattended automation on a Windows workstation where domain Group Policies (GPOs) might forcefully log off or sleep inactive sessions.

## __ICON_GEAR__ How to Activate and Execute

### Step 1: Import the Local Module
Before running the intensive workload, locate the directory and import the module manifest:
```powershell
Import-Module .\PSAwake.psd1 -Force
```

### Step 2: Wrap the Workload in a Wake Lock
Use `Invoke-WithAwake` (or its alias `iawake`) to execute the long-running process safely. This merges execution flags and guarantees a clean state restore even on error or terminal cancellation.

#### Example A: Wrapping a Local Build/Test Script
```powershell
iawake -Name "Full Verification Suite" -DisplayOn {
    .\Invoke-Build.ps1 -FixEncoding -Format -Coverage -Verbosity Normal
}
```

#### Example B: Running a CLI Tool With Arguments
```powershell
iawake -Name "Database Migration" -DisplayOn {
    npm run migrate -- --force
}
```

#### Example C: Keeping Awake until a Specific Hour (e.g., end of workday)
If you want to keep the current session open for interactive tasks:
```powershell
Start-Awake -Until '17:00' -DisplayOn
```

## __ICON_SHIELD__ Fault Tolerance & Safety
- **Ctrl+C Handling:** If you or the parent process interrupts execution, the underlying `finally` block in the stack automatically restores the previous Win32 sleep state.
- **Error Preservation:** If the nested script block fails, the wake lock is released immediately, and the original workload exception is propagated without being masked.
'@

    $agentsContent = $agentsContent.
    Replace('__ICON_TOOLS__', [char]::ConvertFromUtf32(0x1F6E0)).
    Replace('__ICON_FOLDER__', [char]::ConvertFromUtf32(0x1F4C1)).
    Replace('__ICON_SIREN__', [char]::ConvertFromUtf32(0x1F6A8)).
    Replace('__ICON_CRANE__', [char]::ConvertFromUtf32(0x1F3D7))

    $skillContent = $skillContent.
    Replace('__ICON_BULB__', [char]::ConvertFromUtf32(0x1F4A1)).
    Replace('__ICON_TARGET__', [char]::ConvertFromUtf32(0x1F3AF)).
    Replace('__ICON_GEAR__', "$([char]0x2699)$([char]0xFE0F)").
    Replace('__ICON_SHIELD__', [char]::ConvertFromUtf32(0x1F6E1))

    $templates = [ordered]@{}
    $templates['AGENTS.md'] = $agentsContent
    $templates['CLAUDE.md'] = $claudeContent
    $templates['.agents\skills\keep-alive\SKILL.md'] = $skillContent
    return $templates
}

#endregion Private Helpers

#region Public Functions

function Get-AwakeStatus {
    <#
.SYNOPSIS
    Returns the current PSAwake session lock state and OS-wide idle power state.

.DESCRIPTION
    Reports active wake-lock frames (including nesting depth) held by the current PowerShell
    session and queries powrprof.dll (CallNtPowerInformation) without Administrator rights
    to determine whether any process on Windows is currently blocking idle sleep or display off.

.PARAMETER Quiet
    Returns a boolean ($true if the current session holds an active wake lock, $false otherwise).

.EXAMPLE
    Get-AwakeStatus
    Returns a structured PSAwake.Status object for the current session and OS.

.EXAMPLE
    if (awakestatus -Quiet) { 'Wake lock active' }
    Returns a simple boolean for scripts or prompt functions.

.LINK
    about_PSAwake

.LINK
    Start-Awake

.LINK
    Invoke-WithAwake

.LINK
    https://github.com/mamanakis/PS-Tools/blob/main/docs/operations/user-guide.md
#>
    [CmdletBinding()]
    [Alias('awakestatus', 'gawake')]
    [OutputType('PSAwake.Status', [pscustomobject], [bool])]
    param (
        [Parameter()]
        [Alias('q')]
        [switch]$Quiet
    )

    try {
        Initialize-AwakeInterop
    }
    catch {
        $PSCmdlet.ThrowTerminatingError($_)
    }

    $sysRaw = Invoke-Win32GetSystemExecutionState
    $osSystemAwake = if ($null -ne $sysRaw) { [bool]($sysRaw -band 0x00000001) } else { $null }
    $osDisplayAwake = if ($null -ne $sysRaw) { [bool]($sysRaw -band 0x00000002) } else { $null }
    $osAwayMode = if ($null -ne $sysRaw) { [bool]($sysRaw -band 0x00000040) } else { $null }

    $threadStack = Get-AwakeThreadStack
    $stackCount = if ($null -ne $threadStack) { $threadStack.Count } else { 0 }
    $isActive = ($stackCount -gt 0)
    if ($Quiet) {
        return [bool]$isActive
    }

    $topFrame = if ($isActive) { $threadStack.Peek() } else { $null }
    $remaining = if ($isActive -and $null -ne $topFrame.TargetEndTime) {
        $endUtc = if ($null -ne $topFrame.PSObject.Properties['TargetEndTimeUtc'] -and $null -ne $topFrame.TargetEndTimeUtc) {
            $topFrame.TargetEndTimeUtc
        }
        else {
            $topFrame.TargetEndTime.ToUniversalTime()
        }
        $span = $endUtc - (Get-AwakeNow).UtcDateTime
        if ($span.TotalSeconds -gt 0) { [timespan]::FromSeconds([math]::Ceiling($span.TotalSeconds)) } else { [timespan]::Zero }
    }
    else {
        $null
    }

    [PSCustomObject]@{
        PSTypeName        = 'PSAwake.Status'
        ProcessId         = $PID
        IsSessionActive   = $isActive
        NestingDepth      = $stackCount
        SessionMode       = if ($isActive) { $topFrame.Mode } else { 'Inactive' }
        SourceCommand     = if ($isActive) { $topFrame.SourceCommand } else { $null }
        OperationName     = if ($isActive) { $topFrame.OperationName } else { $null }
        StartedAt         = if ($isActive) { $topFrame.StartedAt } else { $null }
        TargetEndTime     = if ($isActive) { $topFrame.TargetEndTime } else { $null }
        Remaining         = $remaining
        OSSystemRequired  = $osSystemAwake
        OSDisplayRequired = $osDisplayAwake
        OSAwayMode        = $osAwayMode
    }
}

function Start-Awake {
    <#
.SYNOPSIS
    Prevents idle-triggered Windows sleep or display timeout.

.DESCRIPTION
    Acquires a continuous Win32 SetThreadExecutionState request for an indefinite period,
    a fixed duration, or until a local target time, and restores the thread's prior execution
    state when finished or interrupted with Ctrl+C.

.PARAMETER Hours
    Hours to keep the session awake. Can be combined with -Minutes and -Seconds.

.PARAMETER Minutes
    Minutes to keep the session awake. Accepts positional input (e.g., awake 45).

.PARAMETER Seconds
    Seconds to keep the session awake.

.PARAMETER Until
    Local target time string. Time-only strings (e.g., '17:00') roll forward to tomorrow if
    already past; explicit date/time strings must be in the future.

.PARAMETER DisplayOn
    Also prevents idle display/monitor power-off.

.PARAMETER NoProgress
    Suppresses the Write-Progress countdown bar during timed sessions.

.PARAMETER Quiet
    Suppresses informational start/restore status messages on stream 6.

.EXAMPLE
    awake 60 -DisplayOn
    Prevents idle system and display sleep for 60 minutes.

.LINK
    about_PSAwake

.LINK
    Invoke-WithAwake

.LINK
    Get-AwakeStatus

.LINK
    https://github.com/mamanakis/PS-Tools/blob/main/docs/operations/user-guide.md
#>
    [CmdletBinding(DefaultParameterSetName = 'Duration', SupportsShouldProcess = $true)]
    [Alias('awake')]
    [OutputType([void])]
    param (
        [Parameter(ParameterSetName = 'Duration')]
        [Alias('h')]
        [ValidateRange(0, 8760)]
        [int]$Hours = 0,

        [Parameter(ParameterSetName = 'Duration', Position = 0)]
        [Alias('m', 'TimeLimit')]
        [ValidateRange(0, 525600)]
        [int]$Minutes = 0,

        [Parameter(ParameterSetName = 'Duration')]
        [Alias('s')]
        [ValidateRange(0, 31536000)]
        [int]$Seconds = 0,

        [Parameter(ParameterSetName = 'Until', Mandatory = $true)]
        [Alias('u')]
        [ValidateNotNullOrEmpty()]
        [string]$Until,

        [Parameter()]
        [Alias('d')]
        [switch]$DisplayOn,

        [Parameter()]
        [switch]$NoProgress,

        [Parameter()]
        [Alias('q')]
        [switch]$Quiet
    )

    $now = Get-AwakeNow
    $endTime = $null

    if ($PSCmdlet.ParameterSetName -eq 'Until') {
        try {
            $endTime = Resolve-AwakeUntil -Until $Until -Now $now
        }
        catch {
            $PSCmdlet.ThrowTerminatingError($_)
        }
        $totalSeconds = [math]::Ceiling(($endTime.UtcDateTime - $now.UtcDateTime).TotalSeconds)
    }
    else {
        $totalSeconds = ([long]$Hours * 3600L) + ([long]$Minutes * 60L) + [long]$Seconds
        if ($totalSeconds -gt 0) {
            $endTime = $now.AddSeconds($totalSeconds)
        }
    }

    $inv = [System.Globalization.CultureInfo]::InvariantCulture
    $modeText = if ($DisplayOn) { 'System + Display' } else { 'System only (screen can sleep)' }
    $targetDesc = if ($null -ne $endTime) { "until $($endTime.ToString('yyyy-MM-dd HH:mm:ss', $inv))" } else { 'indefinitely' }

    if (-not $PSCmdlet.ShouldProcess("Windows Idle Power State ($modeText)", "Keep awake $targetDesc")) {
        return
    }

    try {
        Initialize-AwakeInterop
        $frame = Enter-AwakeState -DisplayOn:$DisplayOn -SourceCommand 'Start-Awake' -OperationName 'Interactive Timer' -TargetEndTime $endTime
    }
    catch {
        $PSCmdlet.ThrowTerminatingError($_)
    }

    $hasInfoPref = $PSBoundParameters.ContainsKey('InformationAction')

    try {
        if ($null -ne $endTime) {
            $endUtc = $endTime.UtcDateTime
            Write-AwakeInfo -Message "Awake [$($frame.Mode)] until $($endTime.ToString('yyyy-MM-dd HH:mm:ss', $inv)). Press Ctrl+C to cancel..." -Quiet $Quiet.IsPresent -RespectCallerPreference $hasInfoPref

            while ((Get-AwakeNow).UtcDateTime -lt $endUtc) {
                $remainingSpan = $endUtc - (Get-AwakeNow).UtcDateTime
                $remainingSec = [math]::Max(0, [math]::Ceiling($remainingSpan.TotalSeconds))

                if (-not $NoProgress -and $totalSeconds -gt 0) {
                    $elapsed = $totalSeconds - $remainingSec
                    $percent = [math]::Min(100, [math]::Max(0, [int](($elapsed / $totalSeconds) * 100)))
                    $fmtRem = Format-AwakeDuration -Duration $remainingSpan
                    $status = "$fmtRem remaining (Ends $($endTime.ToString('HH:mm:ss', $inv)))"
                    Write-Progress -Activity "Awake [$($frame.Mode)]" -Status $status -PercentComplete $percent
                }

                if ($remainingSec -le 0) { break }
                Start-Sleep -Seconds ([math]::Min(5, $remainingSec))
            }
        }
        else {
            Write-AwakeInfo -Message "Awake [$($frame.Mode)] indefinitely. Press Ctrl+C to stop..." -Quiet $Quiet.IsPresent -RespectCallerPreference $hasInfoPref
            while ($true) {
                Start-Sleep -Seconds 60
            }
        }
    }
    finally {
        if (-not $NoProgress -and $null -ne $endTime) {
            Write-Progress -Activity "Awake [$($frame.Mode)]" -Completed
        }

        try {
            Exit-AwakeState -Frame $frame
            Write-AwakeInfo -Message 'Prior Windows sleep state restored.' -Quiet $Quiet.IsPresent -RespectCallerPreference $hasInfoPref
        }
        catch {
            Write-Error -ErrorRecord $_ -ErrorAction Continue
        }
    }
}

function Invoke-WithAwake {
    <#
.SYNOPSIS
    Executes a PowerShell scriptblock or script/executable file while keeping Windows awake.

.DESCRIPTION
    Saves the calling thread's current Win32 execution state, applies a continuous wake lock
    (merging any stronger outer lock on the same thread), runs the target workload, and
    restores the prior execution state in a finally block without masking workload errors
    or leaking scriptblock contents in -WhatIf logs.

.PARAMETER ScriptBlock
    ScriptBlock to execute while keeping the session awake.

.PARAMETER FilePath
    Literal path to an existing .ps1, .cmd, .bat, .exe, or .com file to execute while awake.

.PARAMETER Name
    Friendly non-sensitive label displayed in -WhatIf / -Confirm prompts and status output.

.PARAMETER ArgumentList
    Optional positional arguments passed to the ScriptBlock or FilePath.

.PARAMETER DisplayOn
    Also prevents idle display/monitor timeout during execution.

.PARAMETER Quiet
    Suppresses informational start/completion messages on stream 6.

.EXAMPLE
    iawake -Name 'Nightly Backup' { .\Backup.ps1 } -DisplayOn
    Runs Backup.ps1 with system and display kept awake, using a safe label for transcripts.

.LINK
    about_PSAwake

.LINK
    Start-Awake

.LINK
    Get-AwakeStatus

.LINK
    https://github.com/mamanakis/PS-Tools/blob/main/docs/operations/user-guide.md
#>
    [CmdletBinding(DefaultParameterSetName = 'ScriptBlock', SupportsShouldProcess = $true)]
    [Alias('iawake')]
    [OutputType([psobject])]
    param (
        [Parameter(ParameterSetName = 'ScriptBlock', Mandatory = $true, Position = 0)]
        [ValidateNotNull()]
        [scriptblock]$ScriptBlock,

        [Parameter(ParameterSetName = 'FilePath', Mandatory = $true)]
        [Alias('f', 'Path')]
        [ValidateNotNullOrEmpty()]
        [string]$FilePath,

        [Parameter()]
        [ValidateNotNullOrEmpty()]
        [string]$Name = 'Supplied ScriptBlock',

        [Parameter(Position = 1, ValueFromRemainingArguments = $true)]
        [Alias('Args')]
        [object[]]$ArgumentList,

        [Parameter()]
        [Alias('d')]
        [switch]$DisplayOn,

        [Parameter()]
        [Alias('q')]
        [switch]$Quiet
    )

    $resolvedFilePath = $null
    if ($PSCmdlet.ParameterSetName -eq 'FilePath') {
        try {
            $resolvedFilePath = Resolve-AwakeFilePath -FilePath $FilePath
        }
        catch {
            $PSCmdlet.ThrowTerminatingError($_)
        }
    }

    $operationLabel = if ($PSCmdlet.ParameterSetName -eq 'FilePath' -and -not $PSBoundParameters.ContainsKey('Name')) {
        $resolvedFilePath
    }
    else {
        $Name
    }

    $modeText = if ($DisplayOn) { 'System + Display' } else { 'System only' }

    if (-not $PSCmdlet.ShouldProcess($operationLabel, "Execute with Awake lock [$modeText]")) {
        return
    }

    try {
        Initialize-AwakeInterop
        $frame = Enter-AwakeState -DisplayOn:$DisplayOn -SourceCommand 'Invoke-WithAwake' -OperationName $operationLabel
    }
    catch {
        $PSCmdlet.ThrowTerminatingError($_)
    }

    $hasInfoPref = $PSBoundParameters.ContainsKey('InformationAction')
    $stopwatch = [System.Diagnostics.Stopwatch]::StartNew()

    try {
        Write-AwakeInfo -Message "[Awake: $($frame.Mode)] Running '$operationLabel'..." -Quiet $Quiet.IsPresent -RespectCallerPreference $hasInfoPref

        if ($PSCmdlet.ParameterSetName -eq 'ScriptBlock') {
            if ($ArgumentList) { & $ScriptBlock @ArgumentList } else { & $ScriptBlock }
        }
        else {
            if ($ArgumentList) { & $resolvedFilePath @ArgumentList } else { & $resolvedFilePath }
        }
    }
    finally {
        $stopwatch.Stop()

        try {
            Exit-AwakeState -Frame $frame
            $elapsed = Format-AwakeDuration -Duration $stopwatch.Elapsed -IncludeMilliseconds
            Write-AwakeInfo -Message "[Awake] Completed '$operationLabel' in $elapsed. Prior sleep state restored." -Quiet $Quiet.IsPresent -RespectCallerPreference $hasInfoPref
        }
        catch {
            Write-Error -ErrorRecord $_ -ErrorAction Continue
        }
    }
}

# Reject links and non-directory ancestors before touching a known export path.
function Get-AwakeAgentPathKind {
    [CmdletBinding()]
    [OutputType([string])]
    param (
        [Parameter(Mandatory = $true)]
        [string]$LiteralPath
    )

    $kind = 'Missing'
    $current = $LiteralPath
    $isLeaf = $true
    while ($current) {
        $attributes = $null
        try {
            $attributes = [System.IO.File]::GetAttributes($current)
        }
        catch [System.IO.FileNotFoundException], [System.IO.DirectoryNotFoundException] {
            $attributes = $null
        }
        if ($null -ne $attributes) {
            if ($attributes -band [System.IO.FileAttributes]::ReparsePoint) {
                return 'Unsafe'
            }
            $isDirectory = [bool]($attributes -band [System.IO.FileAttributes]::Directory)
            if ($isLeaf) {
                $kind = if ($isDirectory) { 'Directory' } else { 'File' }
            }
            elseif (-not $isDirectory) {
                return 'Unsafe'
            }
        }
        $parent = [System.IO.Directory]::GetParent($current)
        $current = if ($null -ne $parent) { $parent.FullName } else { $null }
        $isLeaf = $false
    }
    return $kind
}

function Get-AwakeAgentExportHash {
    [CmdletBinding()]
    [OutputType([string])]
    param (
        [Parameter(Mandatory = $true)]
        [string]$LiteralPath,

        [Parameter(Mandatory = $true)]
        [string]$Content
    )

    # Bind the receipt to the path so a copied export is not claimed as owned.
    $boundPath = if ($env:OS -eq 'Windows_NT') { $LiteralPath.ToUpperInvariant() } else { $LiteralPath }
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        $bytes = [System.Text.Encoding]::UTF8.GetBytes("PSAwake export v1`n$boundPath`n$Content")
        return ([System.BitConverter]::ToString($sha.ComputeHash($bytes))).Replace('-', '')
    }
    finally {
        $sha.Dispose()
    }
}

function Test-AwakeManagedAgentFile {
    [CmdletBinding()]
    [OutputType([bool])]
    param (
        [Parameter(Mandatory = $true)]
        [string]$LiteralPath
    )

    $item = Get-Item -LiteralPath $LiteralPath -Force -ErrorAction Stop
    if ($item.Length -gt 65536) { return $false }
    $utf8 = [System.Text.UTF8Encoding]::new($false, $true)
    try {
        # Decode raw bytes so adding a BOM also invalidates the receipt.
        $content = $utf8.GetString([System.IO.File]::ReadAllBytes($LiteralPath))
    }
    catch [System.Text.DecoderFallbackException] {
        return $false
    }
    $receipt = [regex]::Match($content, '(?m)^<!-- PSAwake export v1 sha256=([0-9A-F]{64}) -->\n\z')
    if (-not $receipt.Success -or $receipt.Index -eq 0) { return $false }
    $body = $content.Substring(0, $receipt.Index)
    return (Get-AwakeAgentExportHash -LiteralPath $LiteralPath -Content $body) -ceq $receipt.Groups[1].Value
}

function Export-AwakeAgentSkills {
    <#
.SYNOPSIS
    Exports AI agent configuration files and keep-alive skill metadata into a workspace.

.DESCRIPTION
    Generates AGENTS.md, CLAUDE.md, and .agents/skills/keep-alive/SKILL.md in the target
    directory using UTF-8 (no BOM) encoding and LF line endings. Supports -Clean to remove
    generated files, -Force to overwrite existing files, -PassThru to emit a structured
    PSAwake.AgentSkillsExport summary object, and -WhatIf/-Confirm safety.

.PARAMETER Path
    Target root directory where agent configuration files are written or cleaned.
    Defaults to the module root ($PSScriptRoot).

.PARAMETER Clean
    Removes only unchanged, marked files created by PSAwake at this path. Preserves
    untracked, edited, and older unmarked files. Never deletes directories.

.PARAMETER Force
    Overwrites existing agent configuration files instead of skipping them. An
    overwritten user-owned file remains ineligible for cleanup.

.PARAMETER PassThru
    Returns a PSAwake.AgentSkillsExport custom object detailing target directory,
    generated/removed paths, and actions completed.

.EXAMPLE
    Export-AwakeAgentSkills -Path .
    Generates AGENTS.md, CLAUDE.md, and .agents/skills/keep-alive/SKILL.md in the current directory.

.EXAMPLE
    Export-AwakeAgentSkills -Path . -Force -PassThru
    Overwrites existing agent files and returns a PSAwake.AgentSkillsExport summary object.

.EXAMPLE
    Export-AwakeAgentSkills -Path . -Clean
    Removes only unchanged PSAwake exports from the current directory.

.LINK
    about_PSAwake

.LINK
    https://github.com/mamanakis/PS-Tools/blob/main/docs/operations/user-guide.md
#>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseSingularNouns', '', Justification = 'Exports multiple agent skill files and preserves the public command name.')]
    [CmdletBinding(SupportsShouldProcess = $true)]
    [OutputType('PSAwake.AgentSkillsExport', [pscustomobject])]
    param (
        [Parameter()]
        [ValidateNotNullOrEmpty()]
        [string]$Path = $PSScriptRoot,

        [Parameter()]
        [switch]$Clean,

        [Parameter()]
        [switch]$Force,

        [Parameter()]
        [switch]$PassThru
    )

    $provider = $null
    $drive = $null
    $resolvedTarget = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Path, [ref]$provider, [ref]$drive)
    if ($provider.Name -ne 'FileSystem') { throw 'Agent skills export requires a filesystem path.' }
    $hasInfoPref = $PSBoundParameters.ContainsKey('InformationAction')

    $createdPaths     = [System.Collections.Generic.List[string]]::new()
    $overwrittenPaths = [System.Collections.Generic.List[string]]::new()
    $skippedPaths     = [System.Collections.Generic.List[string]]::new()
    $removedPaths     = [System.Collections.Generic.List[string]]::new()
    $results          = [System.Collections.Generic.List[pscustomobject]]::new()

    $utf8NoBom = [System.Text.UTF8Encoding]::new($false)
    $templates = Get-AwakeAgentSkillTemplate
    foreach ($relPath in $templates.Keys) {
        $destPath = [System.IO.Path]::GetFullPath((Join-Path -Path $resolvedTarget -ChildPath $relPath))
        $kind = Get-AwakeAgentPathKind -LiteralPath $destPath
        $status = 'Skipped'
        if ($kind -notin @('File', 'Missing')) {
            $status = 'UnsafePath'
        }
        elseif ($Clean) {
            if ($kind -eq 'Missing') {
                $status = 'NotFound'
            }
            elseif (-not (Test-AwakeManagedAgentFile -LiteralPath $destPath)) {
                $status = 'Preserved'
            }
            elseif ($PSCmdlet.ShouldProcess($destPath, 'Remove unchanged PSAwake export')) {
                # Recheck after prompting so a user edit does not turn into a deletion.
                if ((Get-AwakeAgentPathKind -LiteralPath $destPath) -eq 'File' -and
                    (Test-AwakeManagedAgentFile -LiteralPath $destPath)) {
                    [System.IO.File]::Delete($destPath)
                    $status = 'Removed'
                }
                else {
                    $status = 'Preserved'
                }
            }
        }
        elseif ($kind -eq 'Missing' -or $Force) {
            $actionVerb = if ($kind -eq 'File') { 'Overwrite agent skills file' } else { 'Create agent skills file' }
            if ($PSCmdlet.ShouldProcess($destPath, $actionVerb)) {
                if ((Get-AwakeAgentPathKind -LiteralPath $destPath) -ne $kind) {
                    throw "Export path changed while awaiting confirmation: $destPath"
                }
                $normalizedLf = ($templates[$relPath] -replace "\r?\n", "`n").TrimEnd() + "`n"
                if ($kind -eq 'Missing' -or (Test-AwakeManagedAgentFile -LiteralPath $destPath)) {
                    $digest = Get-AwakeAgentExportHash -LiteralPath $destPath -Content $normalizedLf
                    $normalizedLf += "<!-- PSAwake export v1 sha256=$digest -->`n"
                }
                $parentDir = [System.IO.Path]::GetDirectoryName($destPath)
                $null = [System.IO.Directory]::CreateDirectory($parentDir)
                $tempFile = Join-Path -Path $parentDir -ChildPath ('.psawake-export-' + [guid]::NewGuid().ToString('N') + '.tmp')
                $stream = [System.IO.File]::Open($tempFile, [System.IO.FileMode]::CreateNew)
                try {
                    try {
                        $bytes = $utf8NoBom.GetBytes($normalizedLf)
                        $stream.Write($bytes, 0, $bytes.Length)
                    }
                    finally {
                        $stream.Dispose()
                    }
                    if ($kind -eq 'File') {
                        [System.IO.File]::Replace($tempFile, $destPath, [NullString]::Value)
                        $status = 'Overwritten'
                    }
                    else {
                        [System.IO.File]::Move($tempFile, $destPath)
                        $status = 'Created'
                    }
                }
                finally {
                    [System.IO.File]::Delete($tempFile)
                }
            }
        }

        switch ($status) {
            'Created' { $createdPaths.Add($destPath) }
            'Overwritten' { $overwrittenPaths.Add($destPath) }
            'Removed' { $removedPaths.Add($destPath) }
            default { $skippedPaths.Add($destPath) }
        }
        $results.Add([PSCustomObject]@{
                RelativePath = $relPath
                FullPath     = $destPath
                Status       = $status
            })
        if ($status -notin @('Skipped', 'NotFound')) {
            Write-AwakeInfo -Message "$status $relPath ($destPath)" -RespectCallerPreference $hasInfoPref
        }
    }

    if ($PassThru) {
        [PSCustomObject]@{
            PSTypeName       = 'PSAwake.AgentSkillsExport'
            TargetPath       = $resolvedTarget
            Action           = if ($Clean) { 'Clean' } else { 'Export' }
            Force            = [bool]$Force
            CreatedPaths     = $createdPaths.ToArray()
            OverwrittenPaths = $overwrittenPaths.ToArray()
            SkippedPaths     = $skippedPaths.ToArray()
            RemovedPaths     = $removedPaths.ToArray()
            Results          = $results.ToArray()
        }
    }
}

#endregion Public Functions

#region Aliases, Completers & Best-Effort Unload

Set-Alias -Name 'awake'       -Value 'Start-Awake'
Set-Alias -Name 'iawake'      -Value 'Invoke-WithAwake'
Set-Alias -Name 'awakestatus' -Value 'Get-AwakeStatus'
Set-Alias -Name 'gawake'      -Value 'Get-AwakeStatus'

Register-ArgumentCompleter -CommandName @('Start-Awake', 'awake') -ParameterName 'Minutes' -ScriptBlock {
    param($commandName, $parameterName, $wordToComplete)
    $null = $commandName, $parameterName
    $presets = @(
        @{ Value = '15'; Tip = '15 minutes' }
        @{ Value = '30'; Tip = '30 minutes' }
        @{ Value = '45'; Tip = '45 minutes' }
        @{ Value = '60'; Tip = '1 hour (60m)' }
        @{ Value = '90'; Tip = '1.5 hours (90m)' }
        @{ Value = '120'; Tip = '2 hours (120m)' }
        @{ Value = '240'; Tip = '4 hours (240m)' }
        @{ Value = '480'; Tip = '8 hours / Full shift (480m)' }
    )
    foreach ($p in $presets) {
        if ($p.Value -like "$wordToComplete*") {
            [System.Management.Automation.CompletionResult]::new($p.Value, $p.Value, 'ParameterValue', $p.Tip)
        }
    }
}

Register-ArgumentCompleter -CommandName @('Start-Awake', 'awake') -ParameterName 'Hours' -ScriptBlock {
    param($commandName, $parameterName, $wordToComplete)
    $null = $commandName, $parameterName
    foreach ($h in @(1, 2, 4, 8, 12, 24, 48)) {
        if ("$h" -like "$wordToComplete*") {
            [System.Management.Automation.CompletionResult]::new("$h", "$h", 'ParameterValue', "$h hour(s)")
        }
    }
}

Register-ArgumentCompleter -CommandName @('Start-Awake', 'awake') -ParameterName 'Until' -ScriptBlock {
    param($commandName, $parameterName, $wordToComplete)
    $null = $commandName, $parameterName
    $inv = [System.Globalization.CultureInfo]::InvariantCulture
    $now = Get-AwakeNow
    $candidates = @(
        @{ Val = '12:00'; Tip = 'Noon local time (12:00 PM)' }
        @{ Val = '17:00'; Tip = 'End of workday local time (5:00 PM)' }
        @{ Val = ($now.AddHours(1).ToString('HH:00', $inv)); Tip = 'Next hour mark' }
        @{ Val = ($now.AddHours(2).ToString('HH:mm', $inv)); Tip = '2 hours from now' }
        @{ Val = '23:59'; Tip = 'End of day (11:59 PM)' }
    )
    foreach ($c in $candidates) {
        $clean = $wordToComplete.Trim('"', "'")
        if ($c.Val -like "$clean*") {
            [System.Management.Automation.CompletionResult]::new("'$($c.Val)'", $c.Val, 'ParameterValue', $c.Tip)
        }
    }
}

Register-ArgumentCompleter -CommandName @('Invoke-WithAwake', 'iawake') -ParameterName 'FilePath' -ScriptBlock {
    param($commandName, $parameterName, $wordToComplete)
    $null = $commandName, $parameterName
    $cleanWord = if ($wordToComplete) { $wordToComplete.Trim('"', "'") } else { '' }
    $search = if ($cleanWord) { "$cleanWord*" } else { '*' }
    Get-ChildItem -Path $search -ErrorAction SilentlyContinue |
        Where-Object { $_.PSIsContainer -or $_.Extension -in '.ps1', '.exe', '.bat', '.cmd', '.com' } |
        ForEach-Object {
            $rel = Resolve-Path -LiteralPath $_.FullName -Relative -ErrorAction SilentlyContinue
            if (-not $rel) { $rel = ".\$($_.Name)" }
            $path = if ($_.PSIsContainer) {
                ($rel -replace '^\.\\', '') + '\'
            }
            else {
                $rel
            }
            $quoted = if ($path -match '\s') { "'$path'" } else { $path }
            [System.Management.Automation.CompletionResult]::new($quoted, $_.Name, 'ProviderItem', $_.FullName)
        }
}

$MyInvocation.MyCommand.ScriptBlock.Module.OnRemove = {
    $currentThread = [System.Environment]::CurrentManagedThreadId
    $threadStack = $null
    if ($script:AwakeStacks.TryRemove($currentThread, [ref]$threadStack) -and $threadStack.Count -gt 0) {
        if ('AwakeInterop.PowerManagement' -as [type]) {
            $frames = $threadStack.ToArray()
            $baseFrame = $frames[$frames.Length - 1]
            $restore = ([uint32]$baseFrame.PreviousRawState) -bor [uint32]2147483648
            [void][AwakeInterop.PowerManagement]::SetThreadExecutionState([AwakeInterop.ExecutionState]$restore)
        }
        $threadStack.Clear()
    }
}

Export-ModuleMember `
    -Function @('Start-Awake', 'Invoke-WithAwake', 'Get-AwakeStatus', 'Export-AwakeAgentSkills') `
    -Alias @('awake', 'iawake', 'awakestatus', 'gawake')

#endregion Aliases, Completers & Best-Effort Unload
