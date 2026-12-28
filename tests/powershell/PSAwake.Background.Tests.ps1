#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }

BeforeAll {
    . (Join-Path -Path $PSScriptRoot -ChildPath 'PSAwake.TestSetup.ps1')
}

Describe 'Awake worker protocol in the instrumented session' {
    BeforeEach {
        $script:workerNow = [datetimeoffset]'2026-12-27T10:00:00Z'
        $script:workerReplies = [System.Collections.Generic.List[hashtable]]::new()
        $script:workerFlags = [System.Collections.Generic.List[uint32]]::new()
        $script:workerWaits = [System.Collections.Generic.List[int]]::new()
        $script:workerInitialDisplay = $null
        $script:workerUpdatedDisplay = $null
        $script:workerStopOnReady = $true
        $script:workerTestRoot = Join-Path -Path $TestDrive -ChildPath ([guid]::NewGuid().ToString('N'))
        $null = [System.IO.Directory]::CreateDirectory($script:workerTestRoot)

        Mock -ModuleName PSAwake Get-AwakeRequestRoot { return $script:workerTestRoot }
        Mock -ModuleName PSAwake Get-AwakeNow { return $script:workerNow }
        Mock -ModuleName PSAwake Get-AwakeLocalTimeZone { return [TimeZoneInfo]::Utc }
        Mock -ModuleName PSAwake Initialize-AwakeInterop {}
        Mock -ModuleName PSAwake Invoke-Win32SetExecutionState {
            $script:workerFlags.Add($RawFlags)
            return [uint32]2147483648
        }
        Mock -ModuleName PSAwake Write-AwakeWorkerReply {
            $script:workerReplies.Add($Value)
            if ($Value.State -eq 'Ready') {
                $script:workerInitialDisplay = $Value.Request.DisplayOn
                if ($script:workerStopOnReady) {
                    $stopPath = Join-Path -Path $script:workerTestRoot -ChildPath "$($Value.Request.Id).stop"
                    [System.IO.File]::WriteAllText($stopPath, '')
                }
            }
        }
        Mock -ModuleName PSAwake Start-Sleep { throw 'Unexpected wait in worker fixture.' }
    }

    It 'Round-trips an absolute deadline and records a display update before cancellation' {
        $script:workerStopOnReady = $false
        $deadline = $script:workerNow.AddMinutes(3)
        $spec = @{
            Command = 'Start-Awake'; UntilUtcTicks = $deadline.UtcDateTime.Ticks
            Options = @{ Name = "Night`tshift"; DisplayOn = $true; AllowDisplayOffWhileLocked = $true }
        }
        Mock -ModuleName PSAwake Get-AwakeSessionLockState {
            if ($script:workerWaits.Count -eq 0) { return 0 }
            return 1
        }
        Mock -ModuleName PSAwake Start-Sleep {
            $script:workerWaits.Add($Milliseconds)
            if ($script:workerWaits.Count -eq 2) {
                $key = $script:workerReplies[0].Request.Id
                $jsonPath = Join-Path -Path $script:workerTestRoot -ChildPath "$key.json"
                $script:workerUpdatedDisplay = (ConvertFrom-Json -InputObject ([System.IO.File]::ReadAllText($jsonPath))).DisplayOn
                $stopPath = Join-Path -Path $script:workerTestRoot -ChildPath "$key.stop"
                [System.IO.File]::WriteAllText($stopPath, '')
            }
            if ($script:workerWaits.Count -gt 2) { throw 'Fixture cancellation did not end the worker.' }
        }

        $clean = & (Get-Module -Name PSAwake) {
            param($Spec)
            Invoke-AwakeRequestWorker -Line (ConvertTo-AwakeRequestWire -Value $Spec)
            return ($null -eq $script:AwakeWorkerSpec)
        } $spec

        $clean | Should -BeTrue
        $script:workerReplies.Count | Should -Be 1
        $script:workerReplies[0].State | Should -Be 'Ready'
        $script:workerReplies[0].Request.Name | Should -BeExactly 'Night shift'
        $script:workerReplies[0].Request.EndTicks | Should -Be $deadline.UtcDateTime.Ticks
        $script:workerInitialDisplay | Should -BeFalse
        $script:workerUpdatedDisplay | Should -BeTrue
        ($script:workerWaits -join ',') | Should -BeExactly '500,500'
        ($script:workerFlags -join ',') | Should -BeExactly '2147483649,2147483651,2147483648'
        @(Get-ChildItem -LiteralPath $script:workerTestRoot -Force).Count | Should -Be 0
    }

    It 'Rejects a reused process ID before opening a handle or acquiring wake' {
        $otherProcessId = if ($PID -eq 42) { 43 } else { 42 }
        $spec = @{ Command = 'Start-Awake'; ProcessStartTicks = [long]42; Options = @{ ProcessId = $otherProcessId } }
        Mock -ModuleName PSAwake Get-AwakeTrackedProcessIdentity { [pscustomobject]@{ StartUtc = [datetime]'2026-12-27' } }
        Mock -ModuleName PSAwake Open-AwakeLaunchProcessHandle { throw 'A reused PID must not be opened.' }

        & (Get-Module -Name PSAwake) {
            param($Spec)
            Invoke-AwakeRequestWorker -Line (ConvertTo-AwakeRequestWire -Value $Spec)
        } $spec

        $script:workerReplies.Count | Should -Be 1
        $script:workerReplies[0].State | Should -Be 'Failed'
        $script:workerReplies[0].ErrorId | Should -BeExactly 'AwakeWorkerFailed'
        Should -Invoke -ModuleName PSAwake -CommandName Open-AwakeLaunchProcessHandle -Times 0 -Exactly
        $script:workerFlags.Count | Should -Be 0
    }

    It 'Attaches to the verified process and releases its handle after cancellation' {
        $otherProcessId = if ($PID -eq 42) { 43 } else { 42 }
        $script:workerTarget = [pscustomobject]@{
            Id = $otherProcessId; SessionId = 9; ProcessName = 'testClient'; StartUtc = $script:workerNow.UtcDateTime
        }
        $script:workerHandle = [Microsoft.Win32.SafeHandles.SafeWaitHandle]::new([IntPtr]1, $false)
        Mock -ModuleName PSAwake Get-AwakeTrackedProcessIdentity { return $script:workerTarget }
        Mock -ModuleName PSAwake Open-AwakeLaunchProcessHandle { return $script:workerHandle }
        Mock -ModuleName PSAwake Test-AwakeProcessExited { return $false }
        $spec = @{
            Command = 'Start-Awake'; ProcessStartTicks = $script:workerTarget.StartUtc.Ticks
            Options = @{ ProcessId = $otherProcessId }
        }
        try {
            & (Get-Module -Name PSAwake) {
                param($Spec)
                Invoke-AwakeRequestWorker -Line (ConvertTo-AwakeRequestWire -Value $Spec)
            } $spec

            $script:workerReplies.Count | Should -Be 1
            $script:workerReplies[0].State | Should -Be 'Ready'
            $script:workerReplies[0].Request.Processes[0].ProcessId | Should -Be $otherProcessId
            $script:workerReplies[0].Request.Processes[0].ProcessName | Should -BeExactly 'testClient'
            $script:workerHandle.IsClosed | Should -BeTrue
            ($script:workerFlags -join ',') | Should -BeExactly '2147483649,2147483648'
        }
        finally { $script:workerHandle.Dispose() }
    }

    It 'Launches through the worker without a picker and publishes the matched client' {
        $spec = @{
            Command = 'Invoke-WithAwake'
            Options = @{ LaunchTarget = 'ms-cloudpc:connect?resource=test'; ProcessNameRegex = '^msrdc$'; StartupTimeoutSeconds = 1 }
        }
        $script:workerHandle = [Microsoft.Win32.SafeHandles.SafeWaitHandle]::new([IntPtr]1, $false)
        Mock -ModuleName PSAwake Get-AwakeLaunchSessionId { return 9 }
        Mock -ModuleName PSAwake Get-AwakeLaunchSnapshot {}
        Mock -ModuleName PSAwake Invoke-AwakeShellLaunch {}
        Mock -ModuleName PSAwake Show-AwakeLaunchPicker { throw 'Worker must never prompt.' }
        Mock -ModuleName PSAwake Open-AwakeLaunchProcessHandle { return $script:workerHandle }
        Mock -ModuleName PSAwake Get-AwakeLaunchCandidateSet {
            return [pscustomobject]@{
                New = @([pscustomobject]@{ Id = 8123; SessionId = 9; ProcessName = 'msrdc'; Key = 'client' })
                Existing = @()
            }
        }
        try {
            & (Get-Module -Name PSAwake) {
                param($Spec)
                Invoke-AwakeRequestWorker -Line (ConvertTo-AwakeRequestWire -Value $Spec)
            } $spec

            Should -Invoke -ModuleName PSAwake -CommandName Show-AwakeLaunchPicker -Times 0 -Exactly
            Should -Invoke -ModuleName PSAwake -CommandName Invoke-AwakeShellLaunch -Times 1 -Exactly -ParameterFilter {
                $Target -eq 'ms-cloudpc:connect?resource=test'
            }
            $script:workerReplies.Count | Should -Be 1
            $script:workerReplies[0].State | Should -Be 'Ready'
            $script:workerReplies[0].Request.Processes[0].ProcessId | Should -Be 8123
            $script:workerReplies[0].Request.Processes[0].ProcessName | Should -BeExactly 'msrdc'
            $script:workerHandle.IsClosed | Should -BeTrue
            @(Get-ChildItem -LiteralPath $script:workerTestRoot -Force).Count | Should -Be 0
        }
        finally { $script:workerHandle.Dispose() }
    }

    It 'Rejects unsupported worker input (<Case>) without opting into arbitrary commands' -ForEach @(
        @{ Case = 'unknown command'; Spec = @{ Command = 'Get-Item'; Options = @{ Path = 'fixture-only' } } }
        @{ Case = 'unexpected option'; Spec = @{ Command = 'Invoke-WithAwake'; Options = @{ FilePath = 'fixture-only' } } }
    ) {
        $null = $Case
        Mock -ModuleName PSAwake Start-Awake { throw 'Unexpected timer.' }
        Mock -ModuleName PSAwake Invoke-WithAwake { throw 'Unexpected workload.' }
        $clean = & (Get-Module -Name PSAwake) {
            param($Spec)
            Invoke-AwakeRequestWorker -Line (ConvertTo-AwakeRequestWire -Value $Spec)
            return ($null -eq $script:AwakeWorkerSpec)
        } $Spec

        $clean | Should -BeTrue
        $script:workerReplies.Count | Should -Be 1
        $script:workerReplies[0].ErrorId | Should -BeExactly 'AwakeWorkerFailed'
        $script:workerReplies[0].Keys.Count | Should -Be 2
        Should -Invoke -ModuleName PSAwake -CommandName Start-Awake -Times 0 -Exactly
        Should -Invoke -ModuleName PSAwake -CommandName Invoke-WithAwake -Times 0 -Exactly
    }
}

Describe 'Awake request registry and cancellation' {
    BeforeEach {
        $owner = [System.Diagnostics.Process]::GetCurrentProcess()
        try {
            $script:registryOwnerTicks = $owner.StartTime.ToUniversalTime().Ticks
            $testRoot = Join-Path -Path $TestDrive -ChildPath ([guid]::NewGuid().ToString('N'))
            $script:registryRoot = Join-Path -Path $testRoot -ChildPath ([string]$owner.SessionId)
        }
        finally { $owner.Dispose() }
        $null = [System.IO.Directory]::CreateDirectory($script:registryRoot)
        Mock -ModuleName PSAwake Get-AwakeRequestRoot { return $script:registryRoot }
    }

    It 'Lists only well-formed records with matching request and owner identities' {
        $id = [guid]::NewGuid()
        $live = @{
            Id = $id.ToString('N'); Name = 'Live request'; SourceCommand = 'Start-Awake'; Background = $true
            OwnerProcessId = $PID; OwnerStartTicks = $script:registryOwnerTicks; DisplayOn = $false
            EndTicks = ([datetime]'2000-01-01').Ticks; DeadlineSeconds = $null; Processes = @()
        }
        $livePath = Join-Path -Path $script:registryRoot -ChildPath "$($live.Id).json"
        [System.IO.File]::WriteAllText($livePath, (ConvertTo-Json -InputObject $live -Depth 5 -Compress))

        $stale = $live.Clone()
        $stale.Id = [guid]::NewGuid().ToString('N')
        $stale.OwnerStartTicks -= 1
        $stalePath = Join-Path -Path $script:registryRoot -ChildPath "$($stale.Id).json"
        [System.IO.File]::WriteAllText($stalePath, (ConvertTo-Json -InputObject $stale -Depth 5 -Compress))
        $mismatchPath = Join-Path -Path $script:registryRoot -ChildPath "$([guid]::NewGuid().ToString('N')).json"
        [System.IO.File]::Copy($livePath, $mismatchPath)
        $brokenPath = Join-Path -Path $script:registryRoot -ChildPath "$([guid]::NewGuid().ToString('N')).json"
        [System.IO.File]::WriteAllText($brokenPath, '{')
        [System.IO.File]::Copy($livePath, (Join-Path -Path $script:registryRoot -ChildPath 'ignored.json'))
        $malformed = $live.Clone()
        $malformed.Id = [guid]::NewGuid().ToString('N')
        $malformed.DeadlineSeconds = 'not a number'
        $malformedPath = Join-Path -Path $script:registryRoot -ChildPath "$($malformed.Id).json"
        [System.IO.File]::WriteAllText($malformedPath, (ConvertTo-Json -InputObject $malformed -Depth 5 -Compress))

        $rows = @(Get-AwakeStatus -Requests)
        $rows | Should -HaveCount 1
        $rows[0].Id | Should -Be $id
        $rows[0].Remaining | Should -Be ([timespan]::Zero)
        $rows[0].WaitingOn | Should -BeNullOrEmpty
    }

    It 'Projects a local end time and rounds the monotonic time remaining' {
        Mock -ModuleName PSAwake Get-AwakeMonotonicTime { return 10.5 }
        $deadlineUtc = ([datetimeoffset]'2030-01-02T03:04:05Z').UtcDateTime
        $data = [pscustomobject]@{
            Id = [guid]::NewGuid().ToString('N'); Name = 'Timed request'; SourceCommand = 'Start-Awake'
            Background = $true; OwnerProcessId = $PID; DisplayOn = $false
            EndTicks = $deadlineUtc.Ticks; DeadlineSeconds = 13; Processes = @()
        }
        $row = & (Get-Module -Name PSAwake) {
            param($Data)
            ConvertTo-AwakeRequestStatus -Data $Data
        } $data

        $row.Mode | Should -BeExactly 'Background'
        $row.TargetEndTime | Should -Be ($deadlineUtc.ToLocalTime())
        $row.Remaining | Should -Be ([timespan]::FromSeconds(3))
    }

    It 'Updates the visible target list without changing an earlier status snapshot' {
        $frame = [pscustomobject]@{
            Id = [guid]::NewGuid(); OperationName = 'Multi-target'; SourceCommand = 'Invoke-WithAwake'
            DisplayOn = $true; TargetEndTimeUtc = $null; DeadlineSeconds = $null
        }
        $pair = @(
            [pscustomobject]@{ Id = 41; ProcessName = 'firstClient' }
            [pscustomobject]@{ Id = 42; ProcessName = 'secondClient' }
        )
        $results = & (Get-Module -Name PSAwake) {
            param($Frame, $Pair)
            $record = Register-AwakeRequest -Frame $Frame -Targets $Pair
            try {
                $before = Get-AwakeStatus -Requests
                [System.IO.File]::WriteAllText($record.StopPath, '')
                $cancelled = Test-AwakeRequestCancellation -Request $record
                Sync-AwakeRequestSnapshot -Request $record -Targets @($Pair[1])
                $after = Get-AwakeStatus -Requests
                [pscustomobject]@{ Before = $before; After = $after; Cancelled = $cancelled }
            }
            finally { Close-AwakeRequestRecord -Request $record }
        } $frame $pair

        $results.Before.Mode | Should -Be 'Foreground'
        $results.Before.TargetEndTime | Should -BeNullOrEmpty
        $results.Before.Remaining | Should -BeNullOrEmpty
        $results.Before.WaitingOn | Should -BeExactly 'firstClient (41), secondClient (42)'
        $results.After.Id | Should -Be $frame.Id
        $results.After.WaitingOn | Should -BeExactly 'secondClient (42)'
        $results.Cancelled | Should -BeFalse
        @(Get-ChildItem -LiteralPath $script:registryRoot -Force).Count | Should -Be 0
    }

    It 'Does not stop an unknown or foreground request by ID' {
        $id = [guid]::NewGuid()
        { Stop-Awake -Id $id -ErrorAction Stop } | Should -Throw -ErrorId 'AwakeBackgroundRequestNotFound*'
        Mock -ModuleName PSAwake Read-AwakeRequestRecord { [pscustomobject]@{ Background = $false } }
        { Stop-Awake -Id $id -ErrorAction Stop } | Should -Throw -ErrorId 'AwakeBackgroundRequestNotFound*'
        @(Get-ChildItem -LiteralPath $script:registryRoot -Filter '*.stop').Count | Should -Be 0
    }

    Context 'Interactive cancellation with substituted console input' {
        BeforeEach {
            $script:selectFirstId = [guid]::NewGuid()
            Mock -ModuleName PSAwake Test-AwakeLaunchPickerHost { return $true }
            Mock -ModuleName PSAwake Get-AwakeRequestStatus {
                [pscustomobject]@{ Id = [guid]::NewGuid(); Name = 'Zulu'; Mode = 'Background'; WaitingOn = '' }
                [pscustomobject]@{ Id = [guid]::NewGuid(); Name = 'Ahead'; Mode = 'Foreground'; WaitingOn = 'firstClient (1)' }
                [pscustomobject]@{ Id = $script:selectFirstId; Name = 'Alpha'; Mode = 'Background'; WaitingOn = 'secondClient (2)' }
            }
            Mock -ModuleName PSAwake Read-AwakeRequestRecord { throw 'No request should be read.' }
        }

        It 'Lets users back out or reject an invalid selection without signaling a request' -ForEach @(
            @{ Reply = ''; Invalid = $false }
            @{ Reply = '3'; Invalid = $true }
            @{ Reply = 'not a number'; Invalid = $true }
        ) {
            $script:selectReply = $Reply
            Mock -ModuleName PSAwake Read-Host { return $script:selectReply }
            if ($Invalid) {
                { Stop-Awake -Select -ErrorAction Stop } | Should -Throw '*Invalid Awake request number*'
            }
            else { Stop-Awake -Select -ErrorAction Stop }
            Should -Invoke -ModuleName PSAwake -CommandName Read-AwakeRequestRecord -Times 0 -Exactly
            @(Get-ChildItem -LiteralPath $script:registryRoot -Filter '*.stop').Count | Should -Be 0
        }

        It 'Lists only background rows, then previews the sorted selection without a stop marker' {
            Mock -ModuleName PSAwake Read-Host { return '1' }
            Mock -ModuleName PSAwake Read-AwakeRequestRecord { [pscustomobject]@{ Background = $true; Name = 'Alpha' } }
            $messages = @(Stop-Awake -Select -WhatIf 6>&1 | Where-Object { $_ -is [System.Management.Automation.InformationRecord] })
            ($messages.MessageData -join "`n") | Should -Match '\[1\] Alpha'
            ($messages.MessageData -join "`n") | Should -Match '\[2\] Zulu'
            ($messages.MessageData -join "`n") | Should -Not -Match 'Ahead'
            Should -Invoke -ModuleName PSAwake -CommandName Read-AwakeRequestRecord -Times 1 -Exactly -ParameterFilter {
                [System.IO.Path]::GetFileNameWithoutExtension($Path) -eq $script:selectFirstId.ToString('N')
            }
            @(Get-ChildItem -LiteralPath $script:registryRoot -Filter '*.stop').Count | Should -Be 0
        }

        It 'Does not prompt when there are no background requests' {
            Mock -ModuleName PSAwake Get-AwakeRequestStatus {}
            Mock -ModuleName PSAwake Read-Host { throw 'No prompt expected.' }
            Stop-Awake -Select -ErrorAction Stop
            Should -Invoke -ModuleName PSAwake -CommandName Read-Host -Times 0 -Exactly
        }
    }
}

Describe 'Awake launch picker input' {
    BeforeEach {
        Mock -ModuleName PSAwake Get-Command {} -ParameterFilter { $Name -eq 'Out-GridView' }
        $script:pickerResponses = [System.Collections.Generic.Queue[string]]::new()
        Mock -ModuleName PSAwake Read-Host { return $script:pickerResponses.Dequeue() }
    }

    It 'Returns the original candidates for a de-duplicated console selection' {
        foreach ($reply in @('unknown', 'E', 'N', '2, 1, 2')) { $script:pickerResponses.Enqueue($reply) }
        Mock -ModuleName PSAwake Get-AwakeLaunchPickerRow {
            [pscustomobject]@{
                Id = $Candidate.Id; ProcessName = $Candidate.ProcessName; StartTime = [datetime]'2026-12-27'
                MainWindowTitle = ''; Path = ''
            }
        }
        $candidates = @(
            [pscustomobject]@{ Id = 41; ProcessName = 'firstClient'; Key = 'first identity' }
            [pscustomobject]@{ Id = 42; ProcessName = 'secondClient'; Key = 'second identity' }
        )
        $result = & (Get-Module -Name PSAwake) {
            param($Candidates)
            Show-AwakeLaunchPicker -New $Candidates -Existing @() -SessionId 9 -WarningAction SilentlyContinue
        } $candidates

        $result.Action | Should -Be 'Track'
        $result.Candidates | Should -HaveCount 2
        $result.Candidates.Key | Should -Contain 'first identity'
        $result.Candidates.Key | Should -Contain 'second identity'
        $script:pickerResponses.Count | Should -Be 0
    }

    It 'Returns to the main picker after an invalid row and handles <Action>' -ForEach @(
        @{ LastReply = 'R'; Action = 'Retry' }
        @{ LastReply = 'C'; Action = 'Cancel' }
    ) {
        foreach ($reply in @('E', '9', 'E', '', $LastReply)) { $script:pickerResponses.Enqueue($reply) }
        Mock -ModuleName PSAwake Get-AwakeLaunchPickerRow {
            [pscustomobject]@{ Id = 42; ProcessName = 'existingClient'; StartTime = [datetime]'2026-12-27'; MainWindowTitle = ''; Path = '' }
        }
        $result = & (Get-Module -Name PSAwake) {
            $existing = @([pscustomobject]@{ Id = 42 })
            Show-AwakeLaunchPicker -New @() -Existing $existing -SessionId 9 -WarningAction SilentlyContinue
        }

        $result.Action | Should -Be $Action
        @($result.Candidates) | Should -HaveCount 0
        $script:pickerResponses.Count | Should -Be 0
    }
}

Describe 'Awake worker startup transport' {
    It 'Flushes a small request frame without waiting for the input stream to close' {
        $sink = [System.IO.MemoryStream]::new()
        try {
            $buffered = [System.IO.BufferedStream]::new($sink, 4096)
            try {
                $result = & (Get-Module -Name PSAwake) {
                    param($Stream, $Sink)
                    $spec = @{ Command = 'Start-Awake'; Options = @{ Seconds = 4 } }
                    $clock = [System.Diagnostics.Stopwatch]::StartNew()
                    Send-AwakeWorkerRequest -Stream $Stream -Spec $spec -Clock $clock -ReadyTimeoutSeconds 5
                    $wire = [Text.Encoding]::ASCII.GetString($Sink.ToArray())
                    [pscustomobject]@{
                        EndsWithNewline = $wire.EndsWith("`n", [System.StringComparison]::Ordinal)
                        Request = ConvertFrom-AwakeRequestWire -Line $wire.TrimEnd([char]10)
                    }
                } $buffered $sink

                $buffered.CanWrite | Should -BeTrue
                $result.EndsWithNewline | Should -BeTrue
                $result.Request.Command | Should -BeExactly 'Start-Awake'
                $result.Request.Options.Seconds | Should -Be 4
            }
            finally { $buffered.Dispose() }
        }
        finally { $sink.Dispose() }
    }

    It 'Reports the supplied timeout when worker I/O does not complete' {
        $pending = [System.Threading.Tasks.TaskCompletionSource[bool]]::new()
        try {
            {
                & (Get-Module -Name PSAwake) {
                    param($Operation)
                    $clock = [System.Diagnostics.Stopwatch]::StartNew()
                    Wait-AwakeWorkerIo -Operation $Operation -Clock $clock -ReadyTimeoutSeconds 0 -TimeoutMessage 'Fixture I/O timeout.'
                } $pending.Task
            } | Should -Throw '*Fixture I/O timeout*'
        }
        finally { [void]$pending.TrySetCanceled() }
    }
}

Describe 'Awake background failure paths' {
    It 'Propagates a failed startup acknowledgement without returning a request' -Skip:($env:OS -ne 'Windows_NT') {
        {
            & (Get-Module -Name PSAwake) {
                Invoke-AwakeDetachedWorker -Spec @{
                    Command = 'Start-Awake'
                    Options = @{ Unsupported = 'fixture' }
                }
            }
        } | Should -Throw '*AwakeWorkerFailed*'
    }

    It 'Allows a foreground wait to proceed after publication failure but fails a background start' {
        $root = Join-Path -Path $TestDrive -ChildPath ([guid]::NewGuid().ToString('N'))
        $null = [System.IO.Directory]::CreateDirectory($root)
        $script:failedPublishRoot = $root
        Mock -ModuleName PSAwake Get-AwakeRequestRoot { return $script:failedPublishRoot }
        Mock -ModuleName PSAwake Write-AwakeRequestSnapshot { throw 'Fixture snapshot failed.' }
        Mock -ModuleName PSAwake Write-AwakeWorkerReply { throw 'Must not acknowledge a failed publication.' }
        $frame = [pscustomobject]@{
            Id = [guid]::NewGuid(); OperationName = 'Failed publication'; SourceCommand = 'Start-Awake'
            DisplayOn = $false; TargetEndTimeUtc = $null; DeadlineSeconds = $null
        }
        $foreground = & (Get-Module -Name PSAwake) {
            param($Frame)
            Register-AwakeRequest -Frame $Frame -Targets @()
        } $frame
        $foreground | Should -BeNullOrEmpty
        {
            & (Get-Module -Name PSAwake) {
                param($Frame)
                $prior = $script:AwakeWorkerSpec
                $script:AwakeWorkerSpec = @{ Command = 'Start-Awake' }
                try { Register-AwakeRequest -Frame $Frame -Targets @() }
                finally { $script:AwakeWorkerSpec = $prior }
            } $frame
        } | Should -Throw '*Fixture snapshot failed*'
        Should -Invoke -ModuleName PSAwake -CommandName Write-AwakeWorkerReply -Times 0 -Exactly
        @(Get-ChildItem -LiteralPath $root -Force).Count | Should -Be 0
    }
}
