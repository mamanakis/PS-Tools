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
    -Function @('Start-Awake', 'Invoke-WithAwake', 'Get-AwakeStatus') `
    -Alias @('awake', 'iawake', 'awakestatus', 'gawake')

#endregion Aliases, Completers & Best-Effort Unload
