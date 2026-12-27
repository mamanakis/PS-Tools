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

    # Version the namespace because Add-Type definitions from older imports stay loaded.
    if (-not ('AwakeInteropV3.PowerManagement' -as [type])) {
        $typeDef = @'
using System;
using System.ComponentModel;
using System.Runtime.InteropServices;
using Microsoft.Win32.SafeHandles;

namespace AwakeInteropV3 {
    [Flags]
    public enum ExecutionState : uint {
        None            = 0x00000000,
        SystemRequired  = 0x00000001,
        DisplayRequired = 0x00000002,
        AwayMode        = 0x00000040,
        Continuous      = 0x80000000
    }

    public struct SessionLockResult {
        public readonly int State;
        public readonly int? BytesReturned;
        public readonly int? Win32Error;
        public readonly string FailureReason;

        internal SessionLockResult(int state, int? bytesReturned, string failureReason = null, int? win32Error = null) {
            State = state;
            BytesReturned = bytesReturned;
            Win32Error = win32Error;
            FailureReason = failureReason;
        }
    }

    public static class PowerManagement {
        private const uint Synchronize = 0x00100000;
        private const uint WaitObject0 = 0;
        private const uint WaitTimeout = 258;
        private const int WtsCurrentSession = -1;
        private const int WtsSessionInfoEx = 25;

        // WTSINFOEXW Level is at 0; the union starts at 8 (LARGE_INTEGER alignment).
        // Two 32-bit fields in WTSINFOEX_LEVEL1W precede SessionFlags.
        private const int WtsSessionFlagsOffset = 16;

        [DllImport("wtsapi32.dll", ExactSpelling = true, SetLastError = true)]
        [return: MarshalAs(UnmanagedType.Bool)]
        private static extern bool WTSQuerySessionInformationW(
            IntPtr server, int sessionId, int infoClass, out IntPtr buffer, out int bytesReturned);

        [DllImport("wtsapi32.dll", ExactSpelling = true)]
        private static extern void WTSFreeMemory(IntPtr buffer);

        [DllImport("kernel32.dll", ExactSpelling = true, SetLastError = true)]
        private static extern SafeWaitHandle OpenProcess(
            uint access, [MarshalAs(UnmanagedType.Bool)] bool inheritHandle, int processId);

        [DllImport("kernel32.dll", ExactSpelling = true, SetLastError = true)]
        private static extern uint WaitForSingleObject(SafeWaitHandle handle, uint milliseconds);

        public static SessionLockResult GetSessionLockState() {
            IntPtr buffer;
            int size;
            if (!WTSQuerySessionInformationW(IntPtr.Zero, WtsCurrentSession, WtsSessionInfoEx, out buffer, out size)) {
                int win32Error = Marshal.GetLastWin32Error();
                // On failure the API does not guarantee that the size was populated.
                return new SessionLockResult(-1, size > 0 ? (int?)size : null, "QueryFailed", win32Error);
            }
            try {
                if (buffer == IntPtr.Zero) {
                    return new SessionLockResult(-1, size, "NullBuffer");
                }
                if (size < WtsSessionFlagsOffset + sizeof(int)) {
                    return new SessionLockResult(-1, size, "BufferTooSmall");
                }
                if (Marshal.ReadInt32(buffer) != 1) {
                    return new SessionLockResult(-1, size, "UnexpectedLevel");
                }
                int flags = Marshal.ReadInt32(buffer, WtsSessionFlagsOffset);
                if (flags != 0 && flags != 1) {
                    return new SessionLockResult(-1, size, "UnexpectedFlags");
                }
                // Windows 7 / Server 2008 R2 reported the lock and unlock values reversed.
                var version = Environment.OSVersion.Version;
                int state = version.Major == 6 && version.Minor == 1 ? 1 - flags : flags;
                return new SessionLockResult(state, size);
            }
            finally {
                if (buffer != IntPtr.Zero) {
                    WTSFreeMemory(buffer);
                }
            }
        }

        public static SafeWaitHandle OpenProcessForWait(int processId) {
            SafeWaitHandle handle = OpenProcess(Synchronize, false, processId);
            if (handle.IsInvalid) {
                int error = Marshal.GetLastWin32Error();
                handle.Dispose();
                throw new Win32Exception(error);
            }
            return handle;
        }

        public static bool HasProcessExited(SafeWaitHandle handle) {
            uint result = WaitForSingleObject(handle, 0);
            if (result == WaitObject0) {
                return true;
            }
            if (result == WaitTimeout) {
                return false;
            }
            throw new Win32Exception(Marshal.GetLastWin32Error());
        }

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
    return [AwakeInteropV3.PowerManagement]::SetThreadExecutionState([AwakeInteropV3.ExecutionState]$RawFlags)
}

function Invoke-Win32GetSystemExecutionState {
    [CmdletBinding()]
    [OutputType([uint32])]
    param()

    $sysFlags = [uint32]0
    # InformationLevel 16 = SystemExecutionState (unprivileged read; 0 = STATUS_SUCCESS)
    $ntStatus = [AwakeInteropV3.PowerManagement]::CallNtPowerInformation(16, [IntPtr]::Zero, 0, [ref]$sysFlags, 4)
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

function Get-AwakeLocalTimeZone {
    [CmdletBinding()]
    [OutputType([System.TimeZoneInfo])]
    param()
    return [System.TimeZoneInfo]::Local
}

function Get-AwakeMonotonicTime {
    [CmdletBinding()]
    [OutputType([double])]
    param()
    return [double][System.Diagnostics.Stopwatch]::GetTimestamp() / [System.Diagnostics.Stopwatch]::Frequency
}

function Invoke-Win32QuerySessionLockState {
    [CmdletBinding()]
    [OutputType('AwakeInteropV3.SessionLockResult')]
    param()
    return [AwakeInteropV3.PowerManagement]::GetSessionLockState()
}

function Get-AwakeSessionLockState {
    [CmdletBinding()]
    [OutputType([int])]
    param()

    $result = Invoke-Win32QuerySessionLockState
    if ($result.State -eq -1) {
        $sizeText = if ($null -eq $result.BytesReturned) { 'Unavailable' } else { $result.BytesReturned }
        $errorText = if ($null -eq $result.Win32Error) { 'NotApplicable' } else { $result.Win32Error }
        $details = 'WTSQuerySessionInformationW (WtsSessionInfoEx, class 25): Reason={0}; BytesReturned={1}; Win32Error={2}.' -f $result.FailureReason, $sizeText, $errorText
        $message = "$details Lock state is unknown; a non-standard or virtualized session (Citrix, VMware, or nested RDP) may be active."
        Write-Verbose -Message $message
        Write-Debug -Message $message
    }
    return [int]$result.State
}

function Open-AwakeProcessHandle {
    [CmdletBinding()]
    [OutputType([Microsoft.Win32.SafeHandles.SafeWaitHandle])]
    param ([Parameter(Mandatory = $true)][int]$ProcessId)
    return [AwakeInteropV3.PowerManagement]::OpenProcessForWait($ProcessId)
}

function Test-AwakeProcessExited {
    [CmdletBinding()]
    [OutputType([bool])]
    param ([Parameter(Mandatory = $true)][Microsoft.Win32.SafeHandles.SafeWaitHandle]$Handle)
    return [AwakeInteropV3.PowerManagement]::HasProcessExited($Handle)
}

function Get-AwakeLaunchError {
    [CmdletBinding()]
    [OutputType([System.Management.Automation.ErrorRecord])]
    param([string]$Id, [string]$Message, [System.Management.Automation.ErrorCategory]$Category)

    return [System.Management.Automation.ErrorRecord]::new(
        [System.InvalidOperationException]::new($Message), $Id, $Category, $null)
}

function Resolve-AwakeLaunchTarget {
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([string]$Target)

    $invalid = 'Specify an existing .lnk, .url, .appref-ms, or .exe file, or an absolute non-file URI.'
    if ($Target -match '[\p{Cc}]') {
        throw (Get-AwakeLaunchError -Id 'AwakeInvalidLaunchTarget' -Message $invalid -Category InvalidArgument)
    }
    $uri = $null
    # Do not interpret drive/provider paths as URIs. Do not use Uri.AbsoluteUri to launch.
    if ($Target -match '^[a-z][a-z0-9+.-]+:(?![\\:])') {
        if ([uri]::TryCreate($Target, [System.UriKind]::Absolute, [ref]$uri) -and -not $uri.IsFile) {
            return [pscustomobject]@{ Value = $Target; IsExecutable = $false }
        }
        throw (Get-AwakeLaunchError -Id 'AwakeInvalidLaunchTarget' -Message $invalid -Category InvalidArgument)
    }
    try {
        $item = Get-Item -LiteralPath $Target -ErrorAction Stop
    }
    catch [System.Management.Automation.PipelineStoppedException] { throw }
    catch { $item = $null }
    if ($item -is [System.IO.FileInfo] -and $item.Extension -in '.lnk', '.url', '.appref-ms', '.exe') {
        return [pscustomobject]@{ Value = $item.FullName; IsExecutable = ($item.Extension -eq '.exe') }
    }
    throw (Get-AwakeLaunchError -Id 'AwakeInvalidLaunchTarget' -Message $invalid -Category InvalidArgument)
}

function ConvertTo-AwakeProcessRegex {
    [CmdletBinding()]
    [OutputType([regex])]
    param([string]$Pattern)

    try {
        $options = [System.Text.RegularExpressions.RegexOptions]::IgnoreCase -bor
        [System.Text.RegularExpressions.RegexOptions]::CultureInvariant
        return [regex]::new($Pattern, $options, [timespan]::FromMilliseconds(50))
    }
    catch [System.ArgumentException] {
        throw (Get-AwakeLaunchError -Id 'AwakeInvalidProcessNameRegex' -Message 'Invalid -ProcessNameRegex pattern.' -Category InvalidArgument)
    }
}

function Get-AwakeLaunchSessionId {
    [CmdletBinding()]
    [OutputType([int])]
    param()

    $process = [System.Diagnostics.Process]::GetCurrentProcess()
    try { return $process.SessionId }
    finally { $process.Dispose() }
}

function Get-AwakeLocalProcessList {
    [CmdletBinding()]
    [OutputType([System.Diagnostics.Process])]
    param()
    return [System.Diagnostics.Process]::GetProcesses()
}

function Get-AwakeLocalProcess {
    [CmdletBinding()]
    [OutputType([System.Diagnostics.Process])]
    param([int]$ProcessId)
    return [System.Diagnostics.Process]::GetProcessById($ProcessId)
}

function Read-AwakeLaunchProcessIdentity {
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([object]$Process, [int]$SessionId, [regex]$NameRegex)

    $ErrorActionPreference = 'Stop' # Function-local: property errors must be catchable.
    try {
        if ($Process.SessionId -ne $SessionId -or $Process.Id -eq $PID) { return }
        $processName = $Process.ProcessName
        if ($null -ne $NameRegex -and -not $NameRegex.IsMatch($processName)) { return }
        $startTime = $Process.StartTime
        if ($startTime -isnot [datetime]) { return }
        $started = $startTime.ToUniversalTime()
        return [pscustomobject]@{
            Id          = $Process.Id
            SessionId   = $SessionId
            ProcessName = $processName
            StartUtc    = $started
            Key         = '{0}:{1}' -f $Process.Id, $started.Ticks
        }
    }
    catch [System.Text.RegularExpressions.RegexMatchTimeoutException] {
        throw (Get-AwakeLaunchError -Id 'AwakeProcessNameRegexTimeout' -Message 'The process name regex exceeded its match timeout. Use a simpler pattern.' -Category OperationTimeout)
    }
    catch [System.ComponentModel.Win32Exception], [System.UnauthorizedAccessException], [System.InvalidOperationException], [System.ArgumentException], [System.Management.Automation.GetValueInvocationException] {
        Write-Verbose 'Skipped a process whose session or identity could not be read.'
    }
}

function Get-AwakeLaunchSnapshot {
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([int]$SessionId, [regex]$NameRegex)

    $processes = @(Get-AwakeLocalProcessList)
    try {
        foreach ($process in $processes) {
            Read-AwakeLaunchProcessIdentity -Process $process -SessionId $SessionId -NameRegex $NameRegex
        }
    }
    finally {
        foreach ($process in $processes) { $process.Dispose() }
    }
}

function Test-AwakeLaunchIdentity {
    [CmdletBinding()]
    [OutputType([bool])]
    param([pscustomobject]$Candidate, [int]$SessionId)

    if ($Candidate.SessionId -ne $SessionId -or $Candidate.Id -eq $PID) { return $false }
    $process = $null
    try {
        $process = Get-AwakeLocalProcess -ProcessId $Candidate.Id
        $actual = Read-AwakeLaunchProcessIdentity -Process $process -SessionId $SessionId
        return ($null -ne $actual -and $actual.StartUtc -eq $Candidate.StartUtc)
    }
    catch [System.ArgumentException], [System.ComponentModel.Win32Exception], [System.UnauthorizedAccessException], [System.InvalidOperationException] {
        return $false
    }
    finally {
        if ($null -ne $process) { $process.Dispose() }
    }
}

function Open-AwakeLaunchProcessHandle {
    [CmdletBinding()]
    [OutputType([Microsoft.Win32.SafeHandles.SafeWaitHandle])]
    param([pscustomobject]$Candidate, [int]$SessionId)

    $handle = $null
    $accepted = $false
    try {
        if (-not (Test-AwakeLaunchIdentity -Candidate $Candidate -SessionId $SessionId)) { return }
        $handle = Open-AwakeProcessHandle -ProcessId $Candidate.Id
        # Close a raced handle before querying it if the PID no longer identifies the candidate.
        if ((Test-AwakeLaunchIdentity -Candidate $Candidate -SessionId $SessionId) -and
            -not (Test-AwakeProcessExited -Handle $handle)) {
            $accepted = $true
            return $handle
        }
    }
    catch [System.ComponentModel.Win32Exception], [System.UnauthorizedAccessException], [System.InvalidOperationException], [System.ArgumentException] {
        Write-Verbose 'A selected process could not be opened for waiting.'
    }
    finally {
        if (-not $accepted -and $null -ne $handle) { $handle.Dispose() }
    }
}

function Invoke-AwakeShellLaunch {
    [CmdletBinding()]
    [OutputType([void])]
    param([string]$Target, [AllowEmptyString()][string]$Arguments)

    $info = [System.Diagnostics.ProcessStartInfo]::new()
    $info.FileName = $Target
    $info.UseShellExecute = $true
    $info.Arguments = $Arguments
    $process = $null
    try { $process = [System.Diagnostics.Process]::Start($info) }
    catch [System.ComponentModel.Win32Exception], [System.InvalidOperationException], [System.ArgumentException], [System.UnauthorizedAccessException] {
        # The native exception may include the URI or arguments. Never forward it.
        throw (Get-AwakeLaunchError -Id 'AwakeShellLaunchFailed' -Message 'Windows could not open the launch target. Check the file, protocol handler, and application policy.' -Category OpenError)
    }
    finally {
        if ($null -ne $process) { $process.Dispose() }
    }
}

function Test-AwakeLaunchPickerHost {
    [CmdletBinding()]
    [OutputType([bool])]
    param()

    if ($Host.Name -ne 'ConsoleHost' -or -not [System.Environment]::UserInteractive -or
        [Console]::IsInputRedirected -or [Console]::IsOutputRedirected -or [Console]::IsErrorRedirected) {
        return $false
    }
    # Be conservative: even an attached console can have been started with -NonInteractive.
    foreach ($argument in [System.Environment]::GetCommandLineArgs()) {
        if ($argument -match '^[-/\u2013\u2014\u2015\u2212]non' -and 'noninteractive'.StartsWith($argument.Substring(1), [System.StringComparison]::OrdinalIgnoreCase)) {
            return $false
        }
    }
    return $true
}

function Read-AwakePickerText {
    [CmdletBinding()]
    [OutputType([string])]
    param([object]$Process, [ValidateSet('MainWindowTitle', 'Path')][string]$Field)

    $ErrorActionPreference = 'Stop'
    try {
        # Picker metadata is optional. Guard each member before reading its value in strict mode.
        $propertyName = if ($Field -eq 'Path') { 'MainModule' } else { 'MainWindowTitle' }
        $property = $Process.PSObject.Properties[$propertyName]
        if ($null -eq $property) { return '' }
        $value = $property.Value
        if ($Field -eq 'Path') {
            if ($null -eq $value) { return '' }
            $fileNameProperty = $value.PSObject.Properties['FileName']
            if ($null -eq $fileNameProperty) { return '' }
            $value = $fileNameProperty.Value
        }
        return (([string]$value) -replace '[\p{Cc}\p{Cf}\p{Zl}\p{Zp}]', ' ')
    }
    catch [System.ComponentModel.Win32Exception], [System.UnauthorizedAccessException], [System.InvalidOperationException], [System.Management.Automation.GetValueInvocationException] {
        return ''
    }
}

function Get-AwakeLaunchPickerRow {
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([pscustomobject]$Candidate, [int]$SessionId)

    if ($Candidate.SessionId -ne $SessionId) { return }
    $process = $null
    try {
        $process = Get-AwakeLocalProcess -ProcessId $Candidate.Id
        $actual = Read-AwakeLaunchProcessIdentity -Process $process -SessionId $SessionId
        if ($null -eq $actual -or $actual.StartUtc -ne $Candidate.StartUtc) { return }
        $title = Read-AwakePickerText -Process $process -Field MainWindowTitle
        $path = Read-AwakePickerText -Process $process -Field Path
        if (Test-AwakeLaunchIdentity -Candidate $Candidate -SessionId $SessionId) {
            return [pscustomobject]@{
                Id              = $actual.Id
                ProcessName     = $actual.ProcessName -replace '[\p{Cc}\p{Cf}\p{Zl}\p{Zp}]', ' '
                StartTime       = $actual.StartUtc.ToLocalTime()
                MainWindowTitle = $title
                Path            = $path
            }
        }
    }
    catch [System.ArgumentException], [System.ComponentModel.Win32Exception], [System.UnauthorizedAccessException], [System.InvalidOperationException] {
        Write-Verbose 'Skipped a process that changed before it could be displayed.'
    }
    finally {
        if ($null -ne $process) { $process.Dispose() }
    }
}

function Select-AwakeLaunchRow {
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([pscustomobject[]]$Rows)

    $grid = Get-Command -Name 'Out-GridView' -CommandType Cmdlet -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($null -ne $grid) {
        try {
            $picked = @($Rows | & $grid -Title 'PSAwake: choose local processes to track' -PassThru -ErrorAction Stop)
            return $picked
        }
        catch [System.Management.Automation.PipelineStoppedException] { throw }
        catch { Write-Verbose 'Grid picker unavailable; using the console picker.' }
    }
    for ($index = 0; $index -lt $Rows.Count; $index++) {
        $row = $Rows[$index]
        $Host.UI.WriteLine(('{0}) {1}  PID {2}  {3:g}  {4}  {5}' -f ($index + 1),
                $row.ProcessName, $row.Id, $row.StartTime, $row.MainWindowTitle, $row.Path))
    }
    $reply = [string](Read-Host -Prompt 'Enter row numbers separated by commas (Enter to go back)' -ErrorAction Stop)
    if ($reply -notmatch '^\s*\d+(?:\s*,\s*\d+)*\s*$') { return }
    $indices = [System.Collections.Generic.HashSet[int]]::new()
    foreach ($token in ($reply -split ',')) {
        $number = 0
        if (-not [int]::TryParse($token, [ref]$number) -or $number -lt 1 -or $number -gt $Rows.Count) {
            Write-Warning 'No processes selected: a row number was out of range.'
            return
        }
        [void]$indices.Add($number - 1)
    }
    foreach ($index in $indices) { $Rows[$index] }
}

function Show-AwakeLaunchPicker {
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([pscustomobject[]]$New, [pscustomobject[]]$Existing, [int]$SessionId)

    while ($true) {
        $choice = ([string](Read-Host -Prompt "PSAwake: [N] New ($($New.Count)), [E] Existing ($($Existing.Count)), [R] Rescan, [C] Cancel (default)" -ErrorAction Stop)).Trim()
        if ($choice -eq 'R') { return [pscustomobject]@{ Action = 'Retry'; Candidates = @() } }
        if ($choice -in '', 'C') { return [pscustomobject]@{ Action = 'Cancel'; Candidates = @() } }
        if ($choice -notin 'N', 'E') { continue }
        $source = if ($choice -eq 'N') { $New } else { $Existing }
        $byId = @{}
        $rows = @(
            foreach ($candidate in $source) {
                $row = Get-AwakeLaunchPickerRow -Candidate $candidate -SessionId $SessionId
                if ($null -ne $row) {
                    $byId[$row.Id] = $candidate
                    $row
                }
            }
        )
        if ($rows.Count -eq 0) {
            Write-Warning 'No eligible processes in that list. Rescan, choose the other list, or cancel.'
            continue
        }
        $chosen = @(Select-AwakeLaunchRow -Rows $rows | ForEach-Object { $byId[$_.Id] } | Where-Object { $null -ne $_ })
        if ($chosen.Count -gt 0) { return [pscustomobject]@{ Action = 'Track'; Candidates = $chosen } }
    }
}

function Get-AwakeLaunchCandidateSet {
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([int]$SessionId, [regex]$NameRegex, [System.Collections.Generic.HashSet[string]]$Baseline,
        [datetime]$LaunchFloor, [int]$StartupTimeoutSeconds, [int]$PollIntervalMilliseconds)

    $deadline = (Get-AwakeMonotonicTime) + $StartupTimeoutSeconds
    do {
        $snapshot = @(Get-AwakeLaunchSnapshot -SessionId $SessionId -NameRegex $NameRegex | Where-Object { $_.SessionId -eq $SessionId })
        $remaining = ($deadline - (Get-AwakeMonotonicTime)) * 1000
        if ($remaining -le 0) { break }
        Start-Sleep -Milliseconds ([int][math]::Min($PollIntervalMilliseconds, [math]::Ceiling($remaining)))
    } while ($true)

    $new = @($snapshot | Where-Object { $_.StartUtc -ge $LaunchFloor -and -not $Baseline.Contains($_.Key) })
    $newKeys = [System.Collections.Generic.HashSet[string]]::new()
    foreach ($candidate in $new) { [void]$newKeys.Add($candidate.Key) }
    if ($null -eq $NameRegex) {
        $new = @($new | Where-Object { $_.ProcessName -notin 'conhost', 'RuntimeBroker', 'msedgewebview2' })
    }
    return [pscustomobject]@{
        New      = $new
        Existing = @($snapshot | Where-Object { -not $newKeys.Contains($_.Key) })
    }
}

function Invoke-AwakeLaunchTracking {
    [CmdletBinding()]
    [OutputType([void])]
    param([string]$Target, [AllowEmptyString()][string]$LaunchArguments, [regex]$NameRegex,
        [int]$StartupTimeoutSeconds, [int]$PollIntervalMilliseconds, [string]$PickerMode)

    $session = Get-AwakeLaunchSessionId
    if ($session -le 0) {
        throw (Get-AwakeLaunchError -Id 'AwakeLaunchRequiresUserSession' -Message 'Launch tracking requires a local Windows user session.' -Category ResourceUnavailable)
    }
    $canPick = $PickerMode -ne 'Never' -and (Test-AwakeLaunchPickerHost)
    if ($PickerMode -eq 'Always' -and -not $canPick) {
        throw (Get-AwakeLaunchError -Id 'AwakeLaunchPickerUnavailable' -Message 'Always requires an interactive console. Use Never for unattended launches.' -Category ResourceUnavailable)
    }
    $baseline = [System.Collections.Generic.HashSet[string]]::new()
    foreach ($candidate in (Get-AwakeLaunchSnapshot -SessionId $session -NameRegex $NameRegex)) {
        if ($candidate.SessionId -eq $session) { [void]$baseline.Add($candidate.Key) }
    }
    $launchFloor = (Get-AwakeNow).UtcDateTime.AddSeconds(-1)
    Invoke-AwakeShellLaunch -Target $Target -Arguments $LaunchArguments

    $handles = [System.Collections.Generic.List[Microsoft.Win32.SafeHandles.SafeWaitHandle]]::new()
    $forcePick = $PickerMode -eq 'Always'
    try {
        while ($handles.Count -eq 0) {
            $found = Get-AwakeLaunchCandidateSet -SessionId $session -NameRegex $NameRegex -Baseline $baseline `
                -LaunchFloor $launchFloor -StartupTimeoutSeconds $StartupTimeoutSeconds -PollIntervalMilliseconds $PollIntervalMilliseconds
            if (-not $forcePick -and $null -ne $NameRegex -and $found.New.Count -eq 1) {
                $selection = $found.New
            }
            elseif ($canPick) {
                $choice = Show-AwakeLaunchPicker -New $found.New -Existing $found.Existing -SessionId $session
                if ($choice.Action -eq 'Cancel') { return }
                if ($choice.Action -eq 'Retry') { $forcePick = $true; continue }
                $selection = $choice.Candidates
            }
            else {
                throw (Get-AwakeLaunchError -Id 'AwakeLaunchUnresolved' -Message 'No unique new process identified. The application may be open. Supply a precise -ProcessNameRegex or use -PickerMode Auto in an interactive console.' -Category ObjectNotFound)
            }

            $seen = [System.Collections.Generic.HashSet[string]]::new()
            foreach ($candidate in $selection) {
                if ($candidate.SessionId -ne $session -or -not $seen.Add($candidate.Key)) { continue }
                $handle = Open-AwakeLaunchProcessHandle -Candidate $candidate -SessionId $session
                if ($null -ne $handle) { $handles.Add($handle) }
            }
            if ($handles.Count -ne $seen.Count -or $handles.Count -eq 0) {
                foreach ($handle in $handles) { $handle.Dispose() }
                $handles.Clear()
                if (-not $canPick) {
                    throw (Get-AwakeLaunchError -Id 'AwakeLaunchUnresolved' -Message 'A selected process exited or was inaccessible. The application may be open.' -Category ResourceUnavailable)
                }
                Write-Warning 'A selected process changed or could not be opened. Rescanning without reopening the app.'
                $forcePick = $true
            }
        }

        while ($handles.Count -gt 0) {
            for ($index = $handles.Count - 1; $index -ge 0; $index--) {
                $handle = $handles[$index]
                try { $exited = Test-AwakeProcessExited -Handle $handle }
                catch [System.ComponentModel.Win32Exception], [System.UnauthorizedAccessException], [System.InvalidOperationException] {
                    Write-Warning 'A tracked process could no longer be monitored.'
                    $exited = $true
                }
                if ($exited) {
                    $handle.Dispose()
                    $handles.RemoveAt($index)
                }
            }
            if ($handles.Count -gt 0) { Start-Sleep -Milliseconds 1000 }
        }
    }
    finally {
        foreach ($handle in $handles) { $handle.Dispose() }
    }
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
        $localOffsetAtNow = $TimeZone.GetUtcOffset($Now)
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

        # A time-only input selects the first occurrence still in the future.
        # If today's gap is already behind the local clock, try tomorrow instead.
        for ($day = 0; $day -lt 2; $day++) {
            if ($effectiveTz.IsInvalidTime($localCandidate)) {
                if ($day -eq 0 -and $localCandidate -le $targetZoneNow.DateTime) {
                    $localCandidate = $localCandidate.AddDays(1)
                    continue
                }
                $ex = [System.ArgumentException]::new(
                    "-Until time '$Until' falls inside a Daylight Saving Time spring-forward gap in '$($effectiveTz.Id)'."
                )
                throw [System.Management.Automation.ErrorRecord]::new(
                    $ex, 'InvalidDstUntilTime', [System.Management.Automation.ErrorCategory]::InvalidArgument, $Until
                )
            }

            $offset = $effectiveTz.GetUtcOffset($localCandidate)
            if ($effectiveTz.IsAmbiguousTime($localCandidate)) {
                # The larger offset gives the earlier UTC occurrence.
                $offsets = $effectiveTz.GetAmbiguousTimeOffsets($localCandidate)
                $offset = if ($offsets[0] -gt $offsets[1]) { $offsets[0] } else { $offsets[1] }
                $first = [datetimeoffset]::new($localCandidate, $offset)
                if ($first -gt $Now) { return $first }
                $offset = if ($offsets[0] -lt $offsets[1]) { $offsets[0] } else { $offsets[1] }
            }
            $candidateDto = [datetimeoffset]::new($localCandidate, $offset)
            if ($candidateDto -gt $Now -or $day -eq 1) { return $candidateDto }
            $localCandidate = $localCandidate.AddDays(1)
        }
    }

    # Full date/time with explicit UTC ('Z') or numeric offset (+/-HH:mm)
    $hasExplicitOffset = $trimmed -match '(?i)(Z|[+-]\d{2}:?\d{2})$'
    if ($hasExplicitOffset) {
        $parsedDto = [datetimeoffset]::MinValue
        $dtoStyles = [System.Globalization.DateTimeStyles]::RoundtripKind
        # TryParse would supply today's date for a time plus offset, or midnight for a date alone.
        $ok = $trimmed -match '\A[0-9]{4}-[0-9]{2}-[0-9]{2}[T ][0-9]{2}:[0-9]{2}(?::[0-9]{2}(?:\.[0-9]{1,7})?)? ?(?:Z|[+-][0-9]{2}:?[0-9]{2})\z' -and
        [datetimeoffset]::TryParse($trimmed, $inv, $dtoStyles, [ref]$parsedDto)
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

        return [System.TimeZoneInfo]::ConvertTime($parsedDto, $effectiveTz)
    }

    # Local full timestamps use the standard-time offset if the clock repeats.
    # Exact full formats prevent implicit dates or midnight, while retaining localized inputs.
    $parsedDt = [datetime]::MinValue
    $dtStyles = [System.Globalization.DateTimeStyles]::None
    if ($trimmed -match '\A[0-9]{4}-[0-9]{2}-[0-9]{2}') {
        $formats = [string[]]@(
            'yyyy-MM-dd H:mm', 'yyyy-MM-dd H:mm:ss', 'yyyy-MM-dd H:mm:ss.FFFFFFF',
            'yyyy-MM-dd h:mm tt', 'yyyy-MM-dd h:mm:ss tt',
            "yyyy-MM-dd'T'HH:mm", "yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd'T'HH:mm:ss.FFFFFFF"
        )
        $ok = [datetime]::TryParseExact($trimmed, $formats, $inv, $dtStyles, [ref]$parsedDt)
    }
    else {
        $formats = [string[]]@('g', 'G', 'f', 'F')
        $dtStyles = [System.Globalization.DateTimeStyles]::AllowWhiteSpaces
        $ok = [datetime]::TryParseExact($trimmed, $formats, $cur, $dtStyles, [ref]$parsedDt) -or
        [datetime]::TryParseExact($trimmed, $formats, $inv, $dtStyles, [ref]$parsedDt)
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
    if ($item -is [System.IO.DirectoryInfo]) {
        $ex = [System.ArgumentException]::new("Path '$FilePath' is a directory. Specify a .ps1, .cmd, .bat, .exe, or .com file.")
        throw [System.Management.Automation.ErrorRecord]::new(
            $ex, 'AwakePathIsDirectory', [System.Management.Automation.ErrorCategory]::InvalidArgument, $FilePath
        )
    }

    if ($item -isnot [System.IO.FileInfo]) {
        $ex = [System.ArgumentException]::new("Path '$FilePath' is not a filesystem file.")
        throw [System.Management.Automation.ErrorRecord]::new(
            $ex, 'AwakePathNotFile', [System.Management.Automation.ErrorCategory]::InvalidArgument, $FilePath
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
    $threadStack = Get-AwakeThreadStack

    # Recover abandoned cleanup on this thread before lending its state to a new frame.
    while ($null -ne $threadStack -and $threadStack.Count -gt 0 -and
        $threadStack.Peek().PSObject.Properties['RestorePending'] -and $threadStack.Peek().RestorePending) {
        Exit-AwakeState -Frame ($threadStack.Peek())
    }
    $nowDto = Get-AwakeNow
    $startedAtSeconds = Get-AwakeMonotonicTime
    $targetLocal = if ($null -ne $TargetEndTime) { $TargetEndTime.LocalDateTime } else { $null }
    $targetUtc = if ($null -ne $TargetEndTime) { $TargetEndTime.UtcDateTime } else { $null }
    $frame = [PSCustomObject]@{
        Id                = [guid]::NewGuid()
        ThreadId          = $currentThread
        PreviousRawState  = [uint32]0
        InheritedRawState = [uint32]0
        EffectiveRawState = [uint32]0
        RestorePending    = $false
        DisplayOn         = $false
        Mode              = 'SystemOnly'
        SourceCommand     = $SourceCommand
        OperationName     = $OperationName
        StartedAt         = $nowDto.LocalDateTime
        StartedAtUtc      = $nowDto.UtcDateTime
        StartedAtSeconds  = $startedAtSeconds
        TargetEndTime     = $targetLocal
        TargetEndTimeUtc  = $targetUtc
        DeadlineSeconds   = $null
    }

    if ($null -ne $threadStack -and $threadStack.Count -gt 0) {
        $frame.InheritedRawState = $threadStack.Peek().EffectiveRawState
    }
    $effectiveFlags = $requestedFlags -bor $frame.InheritedRawState
    $frame.EffectiveRawState = $effectiveFlags
    $frame.DisplayOn = [bool]($effectiveFlags -band 2)
    $frame.Mode = if ($frame.DisplayOn) { 'System + Display' } else { 'SystemOnly' }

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
    $frame.PreviousRawState = $previousRaw
    $preservedMask = $previousRaw -band [uint32]2147483715 # Continuous | System | Display | AwayMode
    $frame.InheritedRawState = $frame.InheritedRawState -bor $preservedMask
    if (($effectiveFlags -band $preservedMask) -ne $preservedMask) {
        $effectiveFlags = $effectiveFlags -bor $preservedMask
        $reapply = Invoke-Win32SetExecutionState -RawFlags $effectiveFlags
        if ($reapply -eq 0) {
            $mergeErrCode = [System.Runtime.InteropServices.Marshal]::GetLastWin32Error()
            $rollbackFlags = ([uint32]$previousRaw) -bor [uint32]2147483648
            $rollbackResult = Invoke-Win32SetExecutionState -RawFlags $rollbackFlags
            $errMessage = 'Failed to merge existing Windows thread execution state flags.'
            if ($rollbackResult -eq 0) {
                # The first call succeeded; keep a recovery record even though acquisition failed.
                $frame.RestorePending = $true
                (Get-AwakeThreadStack -Create).Push($frame)
                $errMessage = "$errMessage Rollback to 0x$($rollbackFlags.ToString('X8')) also failed. Cleanup is pending on this thread."
            }
            $winEx = [System.ComponentModel.Win32Exception]::new($mergeErrCode, $errMessage)
            throw [System.Management.Automation.ErrorRecord]::new(
                $winEx, 'MergeExecutionStateFailed', [System.Management.Automation.ErrorCategory]::InvalidOperation, $effectiveFlags
            )
        }
    }

    $frame.EffectiveRawState = $effectiveFlags
    $frame.DisplayOn = [bool]($effectiveFlags -band 2)
    $frame.Mode = if ($frame.DisplayOn) { 'System + Display' } else { 'SystemOnly' }

    (Get-AwakeThreadStack -Create).Push($frame)
    return $frame
}

function Restore-AwakeNativeState {
    [CmdletBinding()]
    [OutputType([void])]
    param ([Parameter(Mandatory = $true)][uint32]$RawFlags)

    # One bounded retry, always on the acquiring thread.
    for ($attempt = 0; $attempt -lt 2; $attempt++) {
        if ((Invoke-Win32SetExecutionState -RawFlags $RawFlags) -ne 0) { return }
        $errorCode = [System.Runtime.InteropServices.Marshal]::GetLastWin32Error()
    }
    $message = 'Failed to restore prior Windows thread execution state after two attempts. Cleanup is unresolved on this thread; close this PowerShell host if the request persists.'
    $winEx = [System.ComponentModel.Win32Exception]::new($errorCode, $message)
    throw [System.Management.Automation.ErrorRecord]::new(
        $winEx, 'RestoreExecutionStateFailed', [System.Management.Automation.ErrorCategory]::InvalidOperation, $RawFlags
    )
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
    $popCount = 0
    $found = $false
    if ($null -ne $threadStack) {
        foreach ($candidate in $threadStack.ToArray()) {
            $popCount++
            if ($candidate.Id -eq $Frame.Id) {
                $found = $true
                break
            }
            # An outer finally may unwind past children that already tried and failed to restore.
            if (-not $candidate.PSObject.Properties['RestorePending'] -or -not $candidate.RestorePending) { break }
        }
    }
    if (-not $found) {
        $ex = [System.InvalidOperationException]::new(
            "Cannot exit wake-lock frame '$($Frame.Id)' because it is not the active top frame on thread $currentThread."
        )
        throw [System.Management.Automation.ErrorRecord]::new(
            $ex, 'InvalidAwakeFrameOwnership', [System.Management.Automation.ErrorCategory]::InvalidOperation, $Frame
        )
    }

    if ($candidate.PSObject.Properties['RestorePending']) { $candidate.RestorePending = $true }
    $restoreFlags = ([uint32]$candidate.PreviousRawState) -bor [uint32]2147483648
    Restore-AwakeNativeState -RawFlags $restoreFlags
    for ($index = 0; $index -lt $popCount; $index++) {
        [void]$threadStack.Pop()
    }
    if ($threadStack.Count -eq 0) {
        $removed = $null
        [void]$script:AwakeStacks.TryRemove($currentThread, [ref]$removed)
    }
}

function Invoke-AwakeDisplayUpdate {
    [CmdletBinding()]
    [OutputType([void])]
    param (
        [Parameter(Mandatory = $true)][pscustomobject]$Frame,
        [Parameter(Mandatory = $true)][bool]$RequestDisplay
    )

    $stack = Get-AwakeThreadStack
    if ($Frame.ThreadId -ne [System.Environment]::CurrentManagedThreadId -or
        $null -eq $stack -or $stack.Count -eq 0 -or $stack.Peek().Id -ne $Frame.Id) {
        throw 'Only the owning thread may update the active wake-lock frame.'
    }
    $flags = $Frame.InheritedRawState -bor [uint32]2147483649
    if ($RequestDisplay) { $flags = $flags -bor [uint32]2 }
    if ($flags -eq $Frame.EffectiveRawState) { return }

    if ((Invoke-Win32SetExecutionState -RawFlags $flags) -eq 0) {
        throw 'Failed to change the Windows display wake request; ending the lock-aware session.'
    }
    $Frame.EffectiveRawState = $flags
    $Frame.DisplayOn = [bool]($flags -band 2)
    $Frame.Mode = if ($Frame.DisplayOn) { 'System + Display' } else { 'SystemOnly' }
}

function Get-AwakeAgentSkillTemplate {
    [CmdletBinding()]
    [OutputType([System.Collections.Specialized.OrderedDictionary])]
    param()

    $agentsContent = @'
# PSAwake Agent Rules & Context Directory

**PSAwake** is a Windows keep-alive module with inline Win32 interop and no external module runtime dependencies. It requests that Windows defer idle system sleep and display timeout.

## __ICON_TOOLS__ Tech Stack & Platform Constraints
- **Platform:** Windows ONLY (`$env:OS -eq 'Windows_NT'`). On non-Windows OS, fail-fast with `PlatformNotSupported`.
- **PowerShell Versions:** 100% feature parity and compatibility required for both:
  1. **Windows PowerShell 5.1 (Desktop)**
  2. **PowerShell 7 (Core)**
- **Contributor builds:** The pinned Pester 6 toolchain requires Windows PowerShell 5.1 or PowerShell 7.4 or later on Windows. This does not change module runtime compatibility.
- **Syntax Compatibility Rules:**
  - Do NOT use PowerShell 7-only syntax (e.g., no ternary operators `?:`, no null-coalescing `??`, no pipeline chains `&&` / `||`).
  - Keep everything compatible with 5.1 Desktop.
- **Dependencies:** **Zero external runtime dependencies** (no NuGet, no external binaries). Only inline C# interop loaded lazily via `Add-Type`.

## __ICON_FOLDER__ Repository Layout
- In a PSAwake source checkout, start with `docs/README.md` for the repository file map and documentation.
- Ordinary Pester tests, exact-installer acceptance, and Python tooling fixtures are separate under `tests/`. Use the build for ordinary Pester tests and the explicit container for acceptance.
- `PSAwake.psd1` declares the module version and public exports. `PSAwake.BuildSettings.psd1` defines contributor tool pins and the shared coverage floor.
- In an installed module or a workspace with only these exported files, use `Get-Help about_PSAwake` for shipped help. Contributor scripts are available in the source checkout.

## __ICON_SIREN__ Guidelines & Rules of Engagement

### ALWAYS:
- Run `.\Invoke-Build.ps1 -Format` to ensure files adhere to the strict formatting settings in `PSScriptAnalyzerSettings.psd1`.
- Run Pester tests and enforce the shared coverage floor from `PSAwake.BuildSettings.psd1` using:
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
From a trusted source checkout, follow local execution policy. These scripts are not shipped in the module.

- **Run build gates (format check, lint, tests, coverage, and installer compilation):** `.\Invoke-Build.ps1 -CheckFormat -Coverage`
- **Apply formatting and run the build gates:** `.\Invoke-Build.ps1 -Format`
- **Build only the installer:** `.\Build-PSAwakeInstaller.ps1`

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
---
name: keep-alive
description: Use PSAwake to prevent Windows idle sleep during a long-running, approved task. Use for builds, tests, or other workloads that must stay awake until completion; not to bypass lock or logoff policies.
---

# Skill: Long-Running Keep-Alive (via PSAwake)

This skill enables an AI agent to protect long-running background tasks, integration tests, or compilation loops from being interrupted by Windows idle-sleep or screen timeouts on the developer's host machine.

## __ICON_BULB__ Description
This skill leverages the repository's native `PSAwake` keep-alive engine to temporarily acquire a Win32 thread-local wake lock for the duration of an executed scriptblock or process command.

## __ICON_TARGET__ When to Use
- When you are commanded to run heavy tasks (e.g., `.\Invoke-Build.ps1 -Coverage`) that will take more than 2-3 minutes to execute.
- When an approved background task must not be interrupted by Windows idle sleep. PSAwake does not prevent lock or logoff policies.

## __ICON_GEAR__ How to Activate and Execute

### Step 1: Import the Module
If PSAwake is not already loaded, use one of the imports below. Do not reload
PSAwake while it owns a wake request. To switch versions, use a fresh session.

```powershell
# Installed module (from any workspace)
Import-Module PSAwake -ErrorAction Stop

# Or, from a trusted PSAwake source checkout
Import-Module .\PSAwake.psd1 -ErrorAction Stop
```

### Step 2: Wrap the Workload in a Wake Lock
Use `Invoke-WithAwake` (or its alias `iawake`) to wrap the workload. It merges execution flags and attempts to restore the prior state when the workload completes or the call unwinds.

#### Example A: Wrapping a Local Build/Test Script
```powershell
iawake -Name "Full Verification Suite" -DisplayOn {
    .\Invoke-Build.ps1 -FixEncoding -Format -Coverage -Verbosity Normal
}
```

#### Example B: Reading a Workspace Directory
```powershell
iawake -Name "Workspace Inventory" {
    Get-ChildItem -LiteralPath . -File
}
```

#### Example C: Keeping Awake until a Specific Hour (e.g., end of workday)
If you want to keep the current session open for interactive tasks:
```powershell
Start-Awake -Until '17:00' -DisplayOn
```

#### Example D: Tracking a Windows shortcut from the local PC
Use this only for an approved launch. The request follows the selected process, not the remote connection. Keep the default `-PickerMode Never` in unattended automation.

```powershell
iawake -LaunchTarget '.\Cloud PC.lnk' -ProcessNameRegex '^msrdc$' -PickerMode Auto
```

## __ICON_SHIELD__ Fault Tolerance & Safety
- **Cancellation:** If `Ctrl+C` unwinds the call, cleanup attempts to restore the prior Win32 state on the owning thread and retries once if Windows reports failure.
- **Pending restoration:** If both attempts fail, `RestoreExecutionStateFailed` is reported. On the owning thread, `Get-AwakeStatus` can show `Restore pending`; the next wake acquisition on that thread tries to recover first. If the request persists, close the PowerShell host.
- **Workload errors:** The original terminating workload error is not masked by a cleanup failure.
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
    Reports tracked wake-lock frames (including nesting depth and pending restoration) on
    the calling thread. Queries powrprof.dll (CallNtPowerInformation) without Administrator
    rights for Windows-wide idle sleep and display requests.

.PARAMETER Quiet
    Returns $true if this thread has a tracked frame, including pending restoration;
    otherwise returns $false. Does not query Windows-wide flags.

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
    [OutputType('PSAwake.Status', [bool])]
    param (
        [Parameter()]
        [Alias('q')]
        [switch]$Quiet
    )

    $threadStack = Get-AwakeThreadStack
    $stackCount = if ($null -ne $threadStack) { $threadStack.Count } else { 0 }
    $isActive = ($stackCount -gt 0)
    if ($Quiet) {
        return [bool]$isActive
    }

    try {
        Initialize-AwakeInterop
    }
    catch {
        $PSCmdlet.ThrowTerminatingError($_)
    }

    $sysRaw = Invoke-Win32GetSystemExecutionState
    $osSystemAwake = if ($null -ne $sysRaw) { [bool]($sysRaw -band 0x00000001) } else { $null }
    $osDisplayAwake = if ($null -ne $sysRaw) { [bool]($sysRaw -band 0x00000002) } else { $null }

    $topFrame = if ($isActive) { $threadStack.Peek() } else { $null }
    $sampleSeconds = if ($isActive) { Get-AwakeMonotonicTime } else { $null }
    $elapsed = if ($isActive -and $topFrame.PSObject.Properties['StartedAtSeconds']) {
        [timespan]::FromSeconds([math]::Max(0, $sampleSeconds - $topFrame.StartedAtSeconds))
    }
    else { $null }
    $remaining = if ($isActive -and $topFrame.PSObject.Properties['DeadlineSeconds'] -and $null -ne $topFrame.DeadlineSeconds) {
        $secondsLeft = $topFrame.DeadlineSeconds - $sampleSeconds
        [timespan]::FromSeconds([math]::Max(0, [math]::Ceiling($secondsLeft)))
    }
    elseif ($isActive -and $null -ne $topFrame.TargetEndTime) {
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

    $sessionMode = if (-not $isActive) { 'Inactive' }
    elseif ($topFrame.PSObject.Properties['RestorePending'] -and $topFrame.RestorePending) { 'Restore pending' }
    else { $topFrame.Mode }

    [PSCustomObject]@{
        PSTypeName        = 'PSAwake.Status'
        ProcessId         = $PID
        IsSessionActive   = $isActive
        NestingDepth      = $stackCount
        SessionMode       = $sessionMode
        SourceCommand     = if ($isActive) { $topFrame.SourceCommand } else { $null }
        OperationName     = if ($isActive) { $topFrame.OperationName } else { $null }
        StartedAt         = if ($isActive) { $topFrame.StartedAt } else { $null }
        TargetEndTime     = if ($isActive) { $topFrame.TargetEndTime } else { $null }
        Remaining         = $remaining
        Elapsed           = $elapsed
        OSSystemRequired  = $osSystemAwake
        OSDisplayRequired = $osDisplayAwake
        OSAwayMode        = $null # SystemExecutionState does not document an away-mode bit.
    }
}

function Start-Awake {
    <#
.SYNOPSIS
    Prevents idle-triggered Windows sleep or display timeout.

.DESCRIPTION
    Acquires a continuous Win32 SetThreadExecutionState request indefinitely, for a fixed
    duration, until a target time, or while a process runs. A fixed duration uses elapsed time
    starting at acquisition; -Until follows a resolved wall-clock deadline. Cleanup attempts
    to restore the prior state on the owning thread and retries once. If both attempts fail,
    the command reports RestoreExecutionStateFailed and retains the frame for recovery.
    -WhatIf previews the request; -Confirm prompts and acquires only if approved.

.PARAMETER Hours
    Hours to keep the session awake. Can be combined with -Minutes and -Seconds.

.PARAMETER Minutes
    Minutes to keep the session awake. Accepts positional input (e.g., awake 45).
    The -TimeLimit alias is also in minutes, not seconds.

.PARAMETER Seconds
    Seconds to keep the session awake.

.PARAMETER Until
    Local target time string. Time-only strings (e.g., '17:00') roll forward to tomorrow if
    already past; during a repeated hour they select the first future occurrence.
    A timestamp must include a date and a time and be in the future. Use an ISO-style
    timestamp or a standard full local date/time for your culture. An ambiguous full
    local timestamp uses standard time; use an ISO-style offset to select an occurrence.

.PARAMETER ProcessId
    Keeps the system awake while the specified local process is running. Does not start or stop it.
    Mutually exclusive with duration parameters and -Until. The current host cannot be the target.

.PARAMETER AllowDisplayOffWhileLocked
    Requires -DisplayOn. Drops this command's display request when the Windows session is locked,
    and restores it on unlock if this command is still active. The system request is unchanged.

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

        [Parameter(ParameterSetName = 'Process', Mandatory = $true)]
        [ValidateRange(1, 2147483647)]
        [int]$ProcessId,

        [Parameter()]
        [Alias('d')]
        [switch]$DisplayOn,

        [Parameter()]
        [switch]$AllowDisplayOffWhileLocked,

        [Parameter()]
        [switch]$NoProgress,

        [Parameter()]
        [Alias('q')]
        [switch]$Quiet
    )

    if ($AllowDisplayOffWhileLocked -and -not $DisplayOn) {
        throw '-AllowDisplayOffWhileLocked requires -DisplayOn.'
    }
    if ($ProcessId -eq $PID) {
        throw 'Start-Awake cannot bind to its own PowerShell host process.'
    }

    $now = Get-AwakeNow
    $timeZone = Get-AwakeLocalTimeZone
    $endTime = $null
    $totalSeconds = ([long]$Hours * 3600L) + ([long]$Minutes * 60L) + [long]$Seconds
    if ($PSCmdlet.ParameterSetName -eq 'Until') {
        try {
            $endTime = Resolve-AwakeUntil -Until $Until -Now $now -TimeZone $timeZone
        }
        catch {
            $PSCmdlet.ThrowTerminatingError($_)
        }
    }

    $inv = [System.Globalization.CultureInfo]::InvariantCulture
    $modeText = if ($DisplayOn) { 'System + Display' } else { 'System only (screen can sleep)' }
    if ($AllowDisplayOffWhileLocked) { $modeText = "$modeText; allow display off while locked" }
    $targetDesc = if ($null -ne $endTime) { "until $($endTime.ToString('yyyy-MM-dd HH:mm:ss zzz', $inv))" }
    elseif ($totalSeconds -gt 0) { "for $totalSeconds seconds" }
    elseif ($ProcessId -ne 0) { "until process $ProcessId exits" }
    else { 'indefinitely' }

    if (-not $PSCmdlet.ShouldProcess("Windows Idle Power State ($modeText)", "Keep awake $targetDesc")) {
        return
    }

    $frame = $null
    $processHandle = $null
    $waitCompleted = $false
    $isTimed = $null -ne $endTime -or $totalSeconds -gt 0
    $hasInfoPref = $PSBoundParameters.ContainsKey('InformationAction')
    $operationName = if ($ProcessId -ne 0) { "Process $ProcessId" } else { 'Interactive Timer' }
    $isLocked = $false
    try {
        Initialize-AwakeInterop
        if ($ProcessId -ne 0) {
            $processHandle = Open-AwakeProcessHandle -ProcessId $ProcessId
        }
        if ($AllowDisplayOffWhileLocked) {
            $isLocked = (Get-AwakeSessionLockState) -eq 0
        }
        if ($null -ne $processHandle -and (Test-AwakeProcessExited -Handle $processHandle)) {
            throw "Process $ProcessId already exited; no wake request was acquired."
        }
        if ($null -ne $endTime) {
            $untilSeconds = ($endTime.UtcDateTime - (Get-AwakeNow).UtcDateTime).TotalSeconds
            if ($untilSeconds -le 0) { throw 'The -Until deadline passed before a wake request could be acquired.' }
            $totalSeconds = $untilSeconds
        }

        $frame = Enter-AwakeState -DisplayOn:($DisplayOn -and -not $isLocked) -SourceCommand 'Start-Awake' `
            -OperationName $operationName -TargetEndTime $endTime
        if ($isTimed -and $null -eq $endTime) {
            $frame.StartedAtSeconds = Get-AwakeMonotonicTime
            $frame.DeadlineSeconds = $frame.StartedAtSeconds + $totalSeconds
            $endTime = [System.TimeZoneInfo]::ConvertTime((Get-AwakeNow).AddSeconds($totalSeconds), $timeZone)
            $frame.TargetEndTime = $endTime.LocalDateTime
            $frame.TargetEndTimeUtc = $endTime.UtcDateTime
        }

        $activeDesc = if ($null -ne $frame.DeadlineSeconds) {
            "for $totalSeconds seconds (estimated end $($endTime.ToString('yyyy-MM-dd HH:mm:ss zzz', $inv)))"
        }
        else { $targetDesc }
        Write-AwakeInfo -Message "Awake [$($frame.Mode)] $activeDesc. Press Ctrl+C to stop..." -Quiet $Quiet.IsPresent -RespectCallerPreference $hasInfoPref

        $refreshLock = $false
        while ($true) {
            if ($null -ne $processHandle -and (Test-AwakeProcessExited -Handle $processHandle)) { break }
            $waitMilliseconds = if ($AllowDisplayOffWhileLocked -or $null -ne $processHandle) { 1000 }
            elseif ($isTimed) { 5000 }
            else { 60000 }
            if ($isTimed) {
                $remainingSeconds = if ($null -ne $frame.DeadlineSeconds) {
                    $frame.DeadlineSeconds - (Get-AwakeMonotonicTime)
                }
                else { ($endTime.UtcDateTime - (Get-AwakeNow).UtcDateTime).TotalSeconds }
                if ($remainingSeconds -le 0) { break }
            }

            if ($AllowDisplayOffWhileLocked -and $refreshLock) {
                $lockState = Get-AwakeSessionLockState
                # The target may have exited while Windows answered the lock-state query.
                if ($null -ne $processHandle -and (Test-AwakeProcessExited -Handle $processHandle)) { break }
                if ($isTimed) {
                    $expired = if ($null -ne $frame.DeadlineSeconds) { (Get-AwakeMonotonicTime) -ge $frame.DeadlineSeconds }
                    else { (Get-AwakeNow).UtcDateTime -ge $endTime.UtcDateTime }
                    if ($expired) { break }
                }
                # On transient query failure, retain the last known state rather than toggle.
                if ($lockState -eq 0 -or $lockState -eq 1) {
                    $isLocked = $lockState -eq 0
                    Invoke-AwakeDisplayUpdate -Frame $frame -RequestDisplay (-not $isLocked)
                }
            }
            $refreshLock = $true

            if ($isTimed -and -not $NoProgress) {
                $elapsed = $totalSeconds - $remainingSeconds
                $percent = [math]::Min(100, [math]::Max(0, [int](($elapsed / $totalSeconds) * 100)))
                $fmtRem = Format-AwakeDuration -Duration ([timespan]::FromSeconds($remainingSeconds))
                Write-Progress -Activity 'Awake' -Status "$fmtRem remaining [$($frame.Mode)]" -PercentComplete $percent
            }
            if ($isTimed) {
                # Query/formatting time consumes the wait budget too. Round only to milliseconds.
                $millisecondsLeft = if ($null -ne $frame.DeadlineSeconds) {
                    ($frame.DeadlineSeconds - (Get-AwakeMonotonicTime)) * 1000
                }
                else { ($endTime.UtcDateTime - (Get-AwakeNow).UtcDateTime).TotalMilliseconds }
                if ($millisecondsLeft -le 0) { break }
                $waitMilliseconds = [int][math]::Min($waitMilliseconds, [math]::Ceiling($millisecondsLeft))
            }
            Start-Sleep -Milliseconds $waitMilliseconds
        }
        $waitCompleted = $true
    }
    finally {
        try {
            if ($null -ne $frame) {
                try {
                    Exit-AwakeState -Frame $frame
                    Write-AwakeInfo -Message 'Prior Windows sleep state restored.' -Quiet $Quiet.IsPresent -RespectCallerPreference $hasInfoPref
                }
                catch {
                    Write-Error -ErrorRecord $_ -ErrorAction Continue
                }
            }
        }
        finally {
            if ($null -ne $processHandle) { $processHandle.Dispose() }
            if ($null -ne $frame -and $isTimed -and -not $NoProgress) {
                try {
                    Write-Progress -Activity 'Awake' -Completed
                }
                catch {
                    if ($waitCompleted) { throw }
                    # Report this as secondary; the wait loop's error must still reach the caller.
                    Write-Error -ErrorRecord $_ -ErrorAction Continue
                }
            }
        }
    }
}

function Invoke-WithAwake {
    <#
.SYNOPSIS
    Runs a workload or tracks a Windows shell launch while keeping Windows awake.

.DESCRIPTION
    Saves the calling thread's current Win32 execution state, applies a continuous wake lock
    (merging any stronger outer lock on the same thread), and runs the target workload.
    Cleanup attempts to restore the prior state in a finally block and retries once. If both
    attempts fail, the command reports RestoreExecutionStateFailed and retains the frame for
    recovery without masking the original workload error. -WhatIf previews without running the
    workload; -Confirm prompts and runs it if approved. PSAwake's messages do not echo the
    scriptblock contents or launch URI; this does not redact shell transcripts or workload output.
    Use -LaunchTarget for shortcuts, protocol URIs, or detached launchers. The request lasts
    through launch, discovery, and the lifetime of all selected processes in your Windows
    session. Process exit does not necessarily coincide with Remote Desktop disconnect.

.PARAMETER ScriptBlock
    ScriptBlock to execute while keeping the session awake.

.PARAMETER FilePath
    Literal path to an existing .ps1, .cmd, .bat, .exe, or .com file to execute while awake.

.PARAMETER LaunchTarget
    Literal path to an existing .lnk, .url, .appref-ms, or .exe file, or an absolute
    non-file URI. PSAwake asks Windows to open it through the shell and does not request elevation.

.PARAMETER LaunchArguments
    Optional native argument string for a .exe LaunchTarget only. Quote arguments as the
    executable expects. Not accepted for shortcut or URI launches.

.PARAMETER ProcessNameRegex
    Optional case-insensitive, culture-invariant regex matched against ProcessName without
    .exe, with a 50 ms per-match timeout. Only a unique new match can be chosen automatically.

.PARAMETER StartupTimeoutSeconds
    Discovery window after shell activation, 1 to 120 seconds. Default: 15.

.PARAMETER PollIntervalMilliseconds
    Discovery polling interval, 250 to 2000 milliseconds. Default: 750.

.PARAMETER PickerMode
    Never (default) does not prompt. Auto offers a picker when no unique new match can be
    tracked. Always requires an interactive ConsoleHost and always opens the picker after
    discovery. The picker can select new or existing processes, rescan without relaunching,
    or cancel. Cancel releases Awake without closing the application.

.PARAMETER Name
    Friendly non-sensitive label displayed in -WhatIf / -Confirm prompts and status output.
    Defaults to the leaf filename for -FilePath, or a generic label for other modes.

.PARAMETER ArgumentList
    Optional positional arguments passed to the ScriptBlock or FilePath.

.PARAMETER DisplayOn
    Also prevents idle display/monitor timeout during execution.

.PARAMETER Quiet
    Suppresses informational start/restoration messages on stream 6.

.EXAMPLE
    iawake -Name 'Nightly Backup' { .\Backup.ps1 } -DisplayOn
    Runs Backup.ps1 with system and display kept awake, using a safe label for transcripts.

.EXAMPLE
    iawake -LaunchTarget '.\Cloud PC.lnk' -ProcessNameRegex '^msrdc$' -PickerMode Auto
    Launches the shortcut on your local PC and tracks the selected client process, not the connection itself.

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

        [Parameter(ParameterSetName = 'LaunchTarget', Mandatory = $true)]
        [ValidateNotNullOrEmpty()]
        [string]$LaunchTarget,

        [Parameter(ParameterSetName = 'LaunchTarget')]
        [string]$LaunchArguments = '',

        [Parameter(ParameterSetName = 'LaunchTarget')]
        [ValidateNotNullOrEmpty()]
        [string]$ProcessNameRegex,

        [Parameter(ParameterSetName = 'LaunchTarget')]
        [ValidateRange(1, 120)]
        [int]$StartupTimeoutSeconds = 15,

        [Parameter(ParameterSetName = 'LaunchTarget')]
        [ValidateRange(250, 2000)]
        [int]$PollIntervalMilliseconds = 750,

        [Parameter(ParameterSetName = 'LaunchTarget')]
        [ValidateSet('Never', 'Auto', 'Always')]
        [string]$PickerMode = 'Never',

        [Parameter()]
        [ValidateNotNullOrEmpty()]
        [string]$Name = 'Supplied ScriptBlock',

        [Parameter(ParameterSetName = 'ScriptBlock', Position = 1, ValueFromRemainingArguments = $true)]
        [Parameter(ParameterSetName = 'FilePath', Position = 1, ValueFromRemainingArguments = $true)]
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
    $resolvedLaunch = $null
    $nameRegex = $null
    if ($PSCmdlet.ParameterSetName -eq 'FilePath') {
        try {
            $resolvedFilePath = Resolve-AwakeFilePath -FilePath $FilePath
        }
        catch {
            $PSCmdlet.ThrowTerminatingError($_)
        }
    }
    elseif ($PSCmdlet.ParameterSetName -eq 'LaunchTarget') {
        try {
            $resolvedLaunch = Resolve-AwakeLaunchTarget -Target $LaunchTarget
            if ($PSBoundParameters.ContainsKey('ProcessNameRegex')) {
                $nameRegex = ConvertTo-AwakeProcessRegex -Pattern $ProcessNameRegex
            }
            if ($PSBoundParameters.ContainsKey('LaunchArguments') -and -not $resolvedLaunch.IsExecutable) {
                throw (Get-AwakeLaunchError -Id 'AwakeInvalidLaunchArguments' -Message '-LaunchArguments is supported only for an executable launch target.' -Category InvalidArgument)
            }
        }
        catch {
            $PSCmdlet.ThrowTerminatingError($_)
        }
    }

    $operationLabel = if ($PSCmdlet.ParameterSetName -eq 'FilePath' -and -not $PSBoundParameters.ContainsKey('Name')) {
        [System.IO.Path]::GetFileName($resolvedFilePath)
    }
    elseif ($PSCmdlet.ParameterSetName -eq 'LaunchTarget' -and -not $PSBoundParameters.ContainsKey('Name')) {
        'Windows shell launch'
    }
    else {
        $Name
    }

    $modeText = if ($DisplayOn) { 'System + Display' } else { 'System only' }

    if (-not $PSCmdlet.ShouldProcess($operationLabel, "Execute with Awake lock [$modeText]")) {
        return
    }

    $frame = $null
    $stopwatch = $null
    $hasInfoPref = $PSBoundParameters.ContainsKey('InformationAction')
    try {
        try {
            Initialize-AwakeInterop
            $frame = Enter-AwakeState -DisplayOn:$DisplayOn -SourceCommand 'Invoke-WithAwake' -OperationName $operationLabel
        }
        catch {
            $PSCmdlet.ThrowTerminatingError($_)
        }
        $stopwatch = [System.Diagnostics.Stopwatch]::StartNew()
        Write-AwakeInfo -Message "[Awake: $($frame.Mode)] Running '$operationLabel'..." -Quiet $Quiet.IsPresent -RespectCallerPreference $hasInfoPref

        if ($PSCmdlet.ParameterSetName -eq 'ScriptBlock') {
            if ($null -ne $ArgumentList -and $ArgumentList.Count -gt 0) { & $ScriptBlock @ArgumentList } else { & $ScriptBlock }
        }
        elseif ($PSCmdlet.ParameterSetName -eq 'LaunchTarget') {
            Invoke-AwakeLaunchTracking -Target $resolvedLaunch.Value -LaunchArguments $LaunchArguments -NameRegex $nameRegex `
                -StartupTimeoutSeconds $StartupTimeoutSeconds -PollIntervalMilliseconds $PollIntervalMilliseconds -PickerMode $PickerMode
        }
        else {
            if ($null -ne $ArgumentList -and $ArgumentList.Count -gt 0) { & $resolvedFilePath @ArgumentList } else { & $resolvedFilePath }
        }
    }
    finally {
        if ($null -ne $frame) {
            try {
                Exit-AwakeState -Frame $frame
                if ($null -ne $stopwatch) {
                    $stopwatch.Stop()
                    $elapsed = Format-AwakeDuration -Duration $stopwatch.Elapsed -IncludeMilliseconds
                    Write-AwakeInfo -Message "[Awake] Prior sleep state restored for '$operationLabel' after $elapsed." -Quiet $Quiet.IsPresent -RespectCallerPreference $hasInfoPref
                }
            }
            catch {
                Write-Error -ErrorRecord $_ -ErrorAction Continue
            }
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
    $cleanWord = if ($wordToComplete) { $wordToComplete } else { '' }
    if ($cleanWord.StartsWith("'")) {
        $cleanWord = ($cleanWord.Substring(1) -replace "'$", '').Replace("''", "'")
    }
    elseif ($cleanWord.StartsWith('"')) {
        $cleanWord = $cleanWord.Substring(1) -replace '"$', ''
    }
    $split = $cleanWord.LastIndexOfAny([char[]]'\/') + 1
    $prefix = if ($split -gt 0) { $cleanWord.Substring(0, $split) } else { '.\' }
    $leaf = $cleanWord.Substring($split)
    Get-ChildItem -LiteralPath $prefix -ErrorAction SilentlyContinue |
        Where-Object {
            ($_ -is [System.IO.DirectoryInfo] -or
            ($_ -is [System.IO.FileInfo] -and $_.Extension -in '.ps1', '.exe', '.bat', '.cmd', '.com')) -and
            $_.Name.StartsWith($leaf, [System.StringComparison]::OrdinalIgnoreCase)
        } |
        ForEach-Object {
            $isDirectory = $_ -is [System.IO.DirectoryInfo]
            $path = $prefix + $_.Name
            if ($isDirectory) { $path += '\' }
            $quoted = if ($path -match '[^a-zA-Z0-9_.:\\/-]') { "'" + $path.Replace("'", "''") + "'" } else { $path }
            $kind = if ($isDirectory) { 'ProviderContainer' } else { 'ProviderItem' }
            [System.Management.Automation.CompletionResult]::new($quoted, $_.Name, $kind, $_.FullName)
        }
}

$MyInvocation.MyCommand.ScriptBlock.Module.OnRemove = {
    $currentThread = [System.Environment]::CurrentManagedThreadId
    $threadStack = Get-AwakeThreadStack
    if ($null -ne $threadStack -and $threadStack.Count -gt 0) {
        $frames = $threadStack.ToArray()
        $baseFrame = $frames[$frames.Length - 1]
        $restore = ([uint32]$baseFrame.PreviousRawState) -bor [uint32]2147483648
        try {
            Restore-AwakeNativeState -RawFlags $restore
            $removed = $null
            [void]$script:AwakeStacks.TryRemove($currentThread, [ref]$removed)
        }
        catch {
            Write-Error -ErrorRecord $_ -ErrorAction Continue
        }
    }
}

Export-ModuleMember `
    -Function @('Start-Awake', 'Invoke-WithAwake', 'Get-AwakeStatus', 'Export-AwakeAgentSkills') `
    -Alias @('awake', 'iawake', 'awakestatus', 'gawake')

#endregion Aliases, Completers & Best-Effort Unload
