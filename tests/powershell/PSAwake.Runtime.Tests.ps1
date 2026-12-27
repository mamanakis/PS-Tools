#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }

BeforeAll {
    . (Join-Path -Path $PSScriptRoot -ChildPath 'PSAwake.TestSetup.ps1')
}

Describe '1. -WhatIf Safety & Secret Redaction' {
    It 'Does not load Win32 interop or alter power state under -WhatIf' {
        Mock -ModuleName PSAwake Initialize-AwakeInterop {}
        Mock -ModuleName PSAwake Invoke-Win32SetExecutionState { return [uint32]2147483648 }

        Mock -ModuleName PSAwake Open-AwakeProcessHandle {}
        Mock -ModuleName PSAwake Get-AwakeSessionLockState {}
        $otherProcessId = if ($PID -eq 42) { 43 } else { 42 }
        Start-Awake -Minutes 30 -DisplayOn -WhatIf
        Start-Awake -ProcessId $otherProcessId -DisplayOn -AllowDisplayOffWhileLocked -WhatIf
        Should -Invoke -ModuleName PSAwake Open-AwakeProcessHandle -Times 0 -Exactly
        Should -Invoke -ModuleName PSAwake Get-AwakeSessionLockState -Times 0 -Exactly
        Invoke-WithAwake -ScriptBlock { 'noop' } -WhatIf

        Should -Invoke -ModuleName PSAwake Initialize-AwakeInterop -Times 0 -Exactly
        Should -Invoke -ModuleName PSAwake Invoke-Win32SetExecutionState -Times 0 -Exactly
    }

    It 'Never echoes raw ScriptBlock secrets into transcript/host output during -WhatIf' {
        $secretToken = 'TOP_SECRET_API_KEY_99481'
        $transcriptFile = Join-Path $TestDrive 'whatif_transcript.txt'

        Start-Transcript -Path $transcriptFile -Force | Out-Null
        try {
            Invoke-WithAwake -Name 'Token Rotation' -ScriptBlock ([scriptblock]::Create("Write-Output '$secretToken'")) -WhatIf
        }
        finally {
            Stop-Transcript | Out-Null
        }

        $content = Get-Content -LiteralPath $transcriptFile -Raw
        $content | Should -Not -Match $secretToken
        $content | Should -Match 'Token Rotation'
    }
}

Describe 'Native interop platform guard' {
    # PLAT-01: FR-01.4
    It 'PLAT-01 Rejects native requests on an unsupported platform without running the workload' {
        Mock -ModuleName PSAwake Invoke-Win32SetExecutionState { return [uint32]2147483648 }
        $originalOs = $env:OS
        try {
            $env:OS = 'PSAwake-Test-NonWindows'
            { Invoke-WithAwake -Quiet -ScriptBlock { throw 'The workload must not run.' } } |
                Should -Throw -ErrorId 'PlatformNotSupported*'
            Should -Invoke -CommandName Invoke-Win32SetExecutionState -ModuleName PSAwake -Times 0 -Exactly -Scope It
        }
        finally {
            $env:OS = $originalOs
        }
    }
}

Describe '2. Timed Operation & Single Win32 Acquisition' {
    BeforeEach {
        $script:timedNow = [datetimeoffset]'2026-12-13T12:00:00+00:00'
        Mock -ModuleName PSAwake Initialize-AwakeInterop {}
        $script:elapsedSeconds = 0
        Mock -ModuleName PSAwake Get-AwakeNow { return $script:timedNow }
        Mock -ModuleName PSAwake Get-AwakeMonotonicTime { return $script:elapsedSeconds }
        Mock -ModuleName PSAwake Start-Sleep {
            $script:elapsedSeconds += 3
        }
        Mock -ModuleName PSAwake Write-Progress {}
    }

    It 'Acquires state once (no loop spam) and restores exact prior state at completion' {
        # Simulate a pre-existing SystemRequired state (0x80000001 = 2147483649) before Start-Awake
        $script:calls = [System.Collections.Generic.List[uint32]]::new()
        Mock -ModuleName PSAwake Invoke-Win32SetExecutionState {
            $script:calls.Add($RawFlags)
            return [uint32]2147483649
        }

        Start-Awake -Seconds 2 -DisplayOn -NoProgress -Quiet

        # Exactly 2 calls total: 1 acquire (0x80000003) + 1 restore to prior (0x80000001)
        $script:calls.Count | Should -Be 2
        $script:calls[0]    | Should -Be ([uint32]2147483651)
        $script:calls[1]    | Should -Be ([uint32]2147483649)
    }
}

Describe '3. Terminating Error Preservation & Cleanup Isolation' {
    BeforeEach {
        Mock -ModuleName PSAwake Initialize-AwakeInterop {}
        Mock -ModuleName PSAwake Invoke-Win32GetSystemExecutionState { return [uint32]0 }
    }

    # RST-05: FR-03.6
    It 'RST-05 Restores prior state and preserves the workload exception' {
        $script:calls = [System.Collections.Generic.List[uint32]]::new()
        Mock -ModuleName PSAwake Invoke-Win32SetExecutionState {
            $script:calls.Add($RawFlags)
            return [uint32]2147483648
        }

        { Invoke-WithAwake -Quiet -ScriptBlock { throw 'Workload Boom' } } | Should -Throw '*Workload Boom*'

        $script:calls[-1] | Should -Be ([uint32]2147483648)
        (Get-AwakeStatus).IsSessionActive | Should -BeFalse
    }

    # RST-04: FR-03.6
    It 'RST-04 Does not mask the workload exception even if Exit-AwakeState fails under ErrorActionPreference=Stop' {
        $script:callCount = 0
        Mock -ModuleName PSAwake Invoke-Win32SetExecutionState {
            $script:callCount++
            if ($script:callCount -in @(2, 3)) { return [uint32]0 }
            return [uint32]2147483648
        }

        $oldEap = $ErrorActionPreference
        $ErrorActionPreference = 'Stop'
        try {
            $failure = { Invoke-WithAwake -Quiet -ScriptBlock { throw 'Primary Workload Failure' } 2>$null } |
                Should -Throw '*Primary Workload Failure*' -PassThru
            $failure.Exception.Message | Should -BeExactly 'Primary Workload Failure'
            (Get-AwakeStatus).SessionMode | Should -Be 'Restore pending'
            Invoke-WithAwake -Quiet { 'recovered' } | Should -Be 'recovered'
            (Get-AwakeStatus).IsSessionActive | Should -BeFalse
        }
        finally {
            $ErrorActionPreference = $oldEap
        }
    }
}

Describe '4. Nested Invoke-WithAwake Composability' {
    It 'Keeps outer DisplayOn lock active during and after an inner System-only call' {
        Mock -ModuleName PSAwake Initialize-AwakeInterop {}
        Mock -ModuleName PSAwake Invoke-Win32GetSystemExecutionState { return [uint32]3 }

        $script:simulatedOsState = [uint32]2147483648 # Starts at ES_CONTINUOUS (0x80000000)
        $script:history = [System.Collections.Generic.List[uint32]]::new()

        Mock -ModuleName PSAwake Invoke-Win32SetExecutionState {
            $prev = $script:simulatedOsState
            $script:simulatedOsState = $RawFlags
            $script:history.Add($RawFlags)
            return $prev
        }

        Invoke-WithAwake -DisplayOn -Quiet -Name 'Outer' -ScriptBlock {
            (Get-AwakeStatus).NestingDepth | Should -Be 1

            Invoke-WithAwake -Quiet -Name 'Inner' -ScriptBlock {
                $innerStatus = Get-AwakeStatus
                $innerStatus.NestingDepth | Should -Be 2
                # Inner call must NOT downgrade outer DisplayOn lock
                $innerStatus.SessionMode  | Should -Be 'System + Display'
                $script:simulatedOsState  | Should -Be ([uint32]2147483651)
            }

            # After inner exits, outer lock (0x80000003) must still be active!
            $afterInner = Get-AwakeStatus
            $afterInner.IsSessionActive | Should -BeTrue
            $afterInner.NestingDepth    | Should -Be 1
            $script:simulatedOsState    | Should -Be ([uint32]2147483651)
        }

        # After outer exits, baseline state (0x80000000) is restored
        $script:simulatedOsState          | Should -Be ([uint32]2147483648)
        (Get-AwakeStatus).IsSessionActive | Should -BeFalse
    }
}

Describe '5 & 6. -Until Time-Only vs. Full Timestamp Semantics' {
    It 'Rolls time-only input to tomorrow if past, or keeps today if future' {
        InModuleScope PSAwake {
            $refNow = [datetimeoffset]'2026-12-13T18:00:00+00:00'

            $rolled = Resolve-AwakeUntil -Until '17:00' -Now $refNow
            $rolled.Date | Should -Be ([datetime]'2026-12-14').Date
            $rolled.Hour | Should -Be 17

            $sameDay = Resolve-AwakeUntil -Until '21:30' -Now $refNow
            $sameDay.Date | Should -Be ([datetime]'2026-12-13').Date
            $sameDay.Hour | Should -Be 21
        }
    }

    It 'Throws a terminating error when a full date/time timestamp is in the past' {
        { Start-Awake -Until '2020-01-01 17:00' -WhatIf } | Should -Throw '*in the past*'
    }
}

Describe '7. Duration Formatting at 24, 25, and 48 Hours' {
    It 'Formats multi-day durations without wrapping modulo 24 hours' {
        InModuleScope PSAwake {
            Format-AwakeDuration -Duration ([timespan]::FromHours(23.5)) | Should -Be '23:30:00'
            Format-AwakeDuration -Duration ([timespan]::FromHours(24))   | Should -Be '1d 00:00:00'
            Format-AwakeDuration -Duration ([timespan]::FromHours(25))   | Should -Be '1d 01:00:00'
            Format-AwakeDuration -Duration ([timespan]::FromHours(48))   | Should -Be '2d 00:00:00'
            Format-AwakeDuration -Duration ([timespan]::FromHours(25)) -IncludeMilliseconds | Should -Be '1d 01:00:00.00'
        }
    }
}

Describe '8. Strict -FilePath Validation' {
    It 'Rejects missing files, directories, and unsupported extensions' {
        $badTxt = Join-Path $TestDrive 'notes.txt'
        Set-Content -LiteralPath $badTxt -Value 'hello'

        { Invoke-WithAwake -FilePath (Join-Path $TestDrive 'missing.ps1') -WhatIf } | Should -Throw '*Cannot find*'
        { Invoke-WithAwake -FilePath $TestDrive -WhatIf }                           | Should -Throw '*directory*'
        { Invoke-WithAwake -FilePath $badTxt -WhatIf }                              | Should -Throw '*Unsupported file extension*'
    }

    It 'Executes a valid .ps1 script file via -FilePath' {
        Mock -ModuleName PSAwake Initialize-AwakeInterop {}
        Mock -ModuleName PSAwake Invoke-Win32SetExecutionState { return [uint32]2147483648 }

        $goodScript = Join-Path $TestDrive 'worker.ps1'
        Set-Content -LiteralPath $goodScript -Value 'param($x) "Result:$x"'

        $res = Invoke-WithAwake -FilePath $goodScript -ArgumentList 99 -Quiet
        $res | Should -Be 'Result:99'
    }

    It 'Uses the leaf filename in preview and messages unless Name is supplied' {
        Mock -ModuleName PSAwake Initialize-AwakeInterop {}
        Mock -ModuleName PSAwake Invoke-Win32SetExecutionState { return [uint32]2147483648 }

        $worker = Join-Path -Path $TestDrive -ChildPath 'label-worker.ps1'
        # Keep the workload independent of PSAwake state; this test checks labels and file execution.
        Set-Content -LiteralPath $worker -Value '"label worker ran"'
        $transcriptPath = Join-Path -Path $TestDrive -ChildPath 'label-preview.txt'
        $parentPattern = [regex]::Escape((Split-Path -Path $worker -Parent))
        Start-Transcript -Path $transcriptPath -Force | Out-Null
        try {
            Invoke-WithAwake -FilePath $worker -WhatIf
        }
        finally {
            Stop-Transcript | Out-Null
        }
        $preview = Get-Content -LiteralPath $transcriptPath -Raw
        $preview | Should -Match 'label-worker\.ps1'
        $preview | Should -Not -Match "$parentPattern[\\/]label-worker\.ps1"
        Should -Invoke -ModuleName PSAwake Initialize-AwakeInterop -Times 0 -Exactly -Scope It

        $info = $null
        $workloadOutput = Invoke-WithAwake -FilePath $worker -InformationVariable info -InformationAction SilentlyContinue
        $workloadOutput | Should -BeExactly 'label worker ran'
        $messages = $info.MessageData -join "`n"
        $messages | Should -Match "Running 'label-worker\.ps1'"
        $messages | Should -Not -Match "$parentPattern[\\/]label-worker\.ps1"

        $namedInfo = $null
        $namedOutput = Invoke-WithAwake -FilePath $worker -Name 'Reviewed workload' -InformationVariable namedInfo -InformationAction SilentlyContinue
        $namedOutput | Should -BeExactly 'label worker ran'
        $namedMessages = $namedInfo.MessageData -join "`n"
        $namedMessages | Should -Match "Running 'Reviewed workload'"
        $namedMessages | Should -Not -Match 'label-worker\.ps1'
    }

    It 'Preserves omitted, single false-valued, and multiple arguments' {
        $body = 'param($first = "default", $second) [pscustomobject]@{ First = $first; Second = $second }'
        $worker = Join-Path -Path $TestDrive -ChildPath 'argument-worker.ps1'
        Set-Content -LiteralPath $worker -Value $body
        foreach ($target in @(@{ FilePath = $worker }, @{ ScriptBlock = [scriptblock]::Create($body) })) {
            (Invoke-WithAwake @target -Quiet).First | Should -BeExactly 'default'
            foreach ($value in @(0, $false, '')) {
                $received = (Invoke-WithAwake @target -Quiet -ArgumentList @($value)).First
                [object]::Equals($received, $value) | Should -BeTrue
            }
            $pair = Invoke-WithAwake @target -Quiet -ArgumentList @($false, 'second')
            $pair.First | Should -BeFalse
            $pair.Second | Should -BeExactly 'second'
        }
    }

    It 'Rejects a non-filesystem item with the documented path error' {
        { Invoke-WithAwake -FilePath 'Variable:PID' -WhatIf } | Should -Throw -ErrorId 'AwakePathNotFile*'
    }

    It 'Accepts .com files in Resolve-AwakeFilePath' {
        $comFile = Join-Path $TestDrive 'legacy.com'
        Set-Content -LiteralPath $comFile -Value 'dummy'

        InModuleScope PSAwake -Parameters @{ ComFile = $comFile } {
            Resolve-AwakeFilePath -FilePath $ComFile | Should -Be $ComFile
        }
    }
}

Describe '9. Stream Suppression & Native $LASTEXITCODE Preservation' {
    BeforeEach {
        Mock -ModuleName PSAwake Initialize-AwakeInterop {}
        Mock -ModuleName PSAwake Invoke-Win32SetExecutionState { return [uint32]2147483648 }
    }

    It 'Suppresses stream 6 Information records when -Quiet is used and emits them otherwise' {
        $infoQuiet = $null
        Invoke-WithAwake -Quiet -InformationVariable infoQuiet -ScriptBlock { 'ok' } | Out-Null
        $infoQuiet.Count | Should -Be 0

        $infoNormal = $null
        Invoke-WithAwake -InformationVariable infoNormal -InformationAction SilentlyContinue -ScriptBlock { 'ok' } | Out-Null
        $infoNormal.Count | Should -BeGreaterOrEqual 2
    }

    It 'Reports restoration without claiming a throwing workload completed' {
        $workloadFailure = $null
        $infoMessages = $null
        try {
            Invoke-WithAwake -Name 'Failing workload' -InformationVariable infoMessages -InformationAction SilentlyContinue -ScriptBlock {
                throw 'Original workload error'
            }
        }
        catch {
            $workloadFailure = $_
        }
        $workloadFailure.Exception.Message | Should -BeExactly 'Original workload error'
        $messages = $infoMessages.MessageData -join "`n"
        $messages | Should -Match "Prior sleep state restored for 'Failing workload'"
        $messages | Should -Not -Match 'Completed'
    }

    It 'Preserves native executable $LASTEXITCODE without writing automatic variables' -Skip:($env:OS -ne 'Windows_NT') {
        Invoke-WithAwake -Quiet -ScriptBlock { & cmd.exe /c "exit 42" }
        $LASTEXITCODE | Should -Be 42
    }
}

Describe '12. Extended Branch Coverage: Start-Awake, Merge Flags, Status, Completers & OnRemove' {
    BeforeEach {
        Mock -ModuleName PSAwake Initialize-AwakeInterop {}
    }

    Context 'Start-Awake Countdown Progress, -Until, Indefinite Loop & Error Paths' {
        # TIM-01: FR-02.4
        It 'TIM-01 Updates Write-Progress and completes cleanly during a timed countdown' {
            $script:simulatedNow = [datetimeoffset]'2026-12-13T12:00:00+00:00'
            $script:elapsedSeconds = 0
            Mock -ModuleName PSAwake Get-AwakeNow { return $script:simulatedNow }
            Mock -ModuleName PSAwake Get-AwakeMonotonicTime { return $script:elapsedSeconds }
            Mock -ModuleName PSAwake Start-Sleep {
                $script:elapsedSeconds += 3
            }
            Mock -ModuleName PSAwake Write-Progress {}
            Mock -ModuleName PSAwake Invoke-Win32SetExecutionState { return [uint32]2147483648 }

            Start-Awake -Seconds 2 -Quiet

            Should -Invoke -ModuleName PSAwake Write-Progress -Times 2 -Exactly
        }

        It 'Runs happy-path -Until countdown and rejects unparseable -Until strings' {
            $script:untilNow = [datetimeoffset]'2026-12-13T16:59:58+00:00'
            Mock -ModuleName PSAwake Get-AwakeNow { return $script:untilNow }
            Mock -ModuleName PSAwake Get-AwakeLocalTimeZone { return [System.TimeZoneInfo]::Utc }
            Mock -ModuleName PSAwake Start-Sleep {
                $script:untilNow = $script:untilNow.AddSeconds(5)
            }
            Mock -ModuleName PSAwake Invoke-Win32SetExecutionState { return [uint32]2147483648 }

            $capturedInfo = $null
            Start-Awake -Until '17:00:00' -NoProgress -InformationAction SilentlyContinue -InformationVariable capturedInfo
            $capturedInfo.Count | Should -BeGreaterOrEqual 2

            { Start-Awake -Until 'not-a-valid-time' -WhatIf } | Should -Throw '*Cannot parse -Until*'
        }

        It 'Executes indefinite loop and restores prior state in finally when interrupted' {
            $script:stateCalls = [System.Collections.Generic.List[uint32]]::new()
            Mock -ModuleName PSAwake Invoke-Win32GetSystemExecutionState { return [uint32]0 }
            Mock -ModuleName PSAwake Invoke-Win32SetExecutionState {
                $script:stateCalls.Add($RawFlags)
                return [uint32]2147483648
            }
            Mock -ModuleName PSAwake Start-Sleep {
                throw 'SentinelStopIndefinite'
            }

            { Start-Awake -Quiet } | Should -Throw '*SentinelStopIndefinite*'

            $script:stateCalls.Count | Should -Be 2
            $script:stateCalls[0] | Should -Be ([uint32]2147483649)
            $script:stateCalls[1] | Should -Be ([uint32]2147483648)
            (Get-AwakeStatus).IsSessionActive | Should -BeFalse
        }

        It 'Throws terminating error when Enter-AwakeState fails and logs non-terminating error when Exit-AwakeState fails' {
            Mock -ModuleName PSAwake Invoke-Win32SetExecutionState { return [uint32]0 }
            { Start-Awake -Seconds 1 -NoProgress -Quiet } | Should -Throw '*Failed to set Windows thread execution state*'
            InModuleScope PSAwake {
                $script:AwakeStacks.ContainsKey([System.Environment]::CurrentManagedThreadId) | Should -BeFalse
            }

            $script:seq = 0
            $script:clock = [datetimeoffset]'2026-12-13T10:00:00+00:00'
            $script:elapsedSeconds = 0
            Mock -ModuleName PSAwake Get-AwakeNow { return $script:clock }
            Mock -ModuleName PSAwake Get-AwakeMonotonicTime { return $script:elapsedSeconds }
            Mock -ModuleName PSAwake Start-Sleep { $script:elapsedSeconds += 5 }
            Mock -ModuleName PSAwake Invoke-Win32SetExecutionState {
                $script:seq++
                if ($script:seq -in @(2, 3)) { return [uint32]0 }
                return [uint32]2147483648
            }

            $restoreErrors = $null
            Start-Awake -Seconds 1 -NoProgress -Quiet -ErrorVariable restoreErrors -ErrorAction SilentlyContinue 2>$null
            $restoreErrors.Count | Should -BeGreaterOrEqual 1
            $restoreErrors[0].FullyQualifiedErrorId | Should -Match 'RestoreExecutionStateFailed'
            $script:seq | Should -Be 3
            Invoke-WithAwake -Quiet {}
            $script:seq | Should -Be 6
        }
    }

    Context 'Enter-AwakeState External Thread Flag Merge' {
        It 'Merges pre-existing non-PSAwake DisplayRequired flags when stack is empty' {
            $script:mergeCalls = [System.Collections.Generic.List[uint32]]::new()
            Mock -ModuleName PSAwake Invoke-Win32SetExecutionState {
                $script:mergeCalls.Add($RawFlags)
                if ($script:mergeCalls.Count -eq 1) {
                    # 0x80000002 = Continuous + DisplayRequired already held on thread
                    return [uint32]2147483650
                }
                return [uint32]2147483651
            }

            Invoke-WithAwake -Quiet -ScriptBlock { 'merged' } | Should -Be 'merged'

            $script:mergeCalls.Count | Should -Be 3
            $script:mergeCalls[0] | Should -Be ([uint32]2147483649)
            $script:mergeCalls[1] | Should -Be ([uint32]2147483651)
            $script:mergeCalls[2] | Should -Be ([uint32]2147483650)
        }

        It 'Rolls back to PreviousRawState and throws MergeExecutionStateFailed if re-applying merged flags returns 0' {
            $script:mergeFailCalls = [System.Collections.Generic.List[uint32]]::new()
            Mock -ModuleName PSAwake Invoke-Win32SetExecutionState {
                $script:mergeFailCalls.Add($RawFlags)
                if ($script:mergeFailCalls.Count -eq 1) { return [uint32]2147483650 }
                if ($script:mergeFailCalls.Count -eq 2) { return [uint32]0 }
                return [uint32]2147483649
            }

            { Invoke-WithAwake -Quiet -ScriptBlock { 'unreachable' } } |
                Should -Throw '*Failed to merge existing Windows thread execution state*'

            $script:mergeFailCalls.Count | Should -Be 3
            $script:mergeFailCalls[0] | Should -Be ([uint32]2147483649)
            $script:mergeFailCalls[1] | Should -Be ([uint32]2147483651)
            $script:mergeFailCalls[2] | Should -Be ([uint32]2147483650)
            InModuleScope PSAwake {
                $script:AwakeStacks.ContainsKey([System.Environment]::CurrentManagedThreadId) | Should -BeFalse
            }
        }
    }

    Context 'Get-AwakeStatus Timed Remaining, Quiet Mode & Null OS Fallback' {
        It 'Computes positive and zero Remaining spans and handles null OS query results' {
            Mock -ModuleName PSAwake Invoke-Win32GetSystemExecutionState { return $null }

            $nullStatus = Get-AwakeStatus
            $nullStatus.OSSystemRequired | Should -BeNullOrEmpty
            $nullStatus.OSDisplayRequired | Should -BeNullOrEmpty
            $nullStatus.OSAwayMode | Should -BeNullOrEmpty
            (Get-AwakeStatus -Quiet) | Should -BeFalse

            InModuleScope PSAwake {
                $futureFrame = [PSCustomObject]@{
                    Id                = [guid]::NewGuid()
                    ThreadId          = [System.Environment]::CurrentManagedThreadId
                    PreviousRawState  = [uint32]2147483648
                    EffectiveRawState = [uint32]2147483649
                    Mode              = 'SystemOnly'
                    SourceCommand     = 'Start-Awake'
                    OperationName     = 'FutureTimer'
                    StartedAt         = (Get-Date).AddMinutes(-1)
                    TargetEndTime     = (Get-Date).AddMinutes(5)
                }
                $threadStack = Get-AwakeThreadStack -Create
                $threadStack.Push($futureFrame)
                try {
                    $stFuture = Get-AwakeStatus
                    $stFuture.Remaining.TotalSeconds | Should -BeGreaterThan 0
                    (Get-AwakeStatus -Quiet) | Should -BeTrue
                }
                finally {
                    [void]$threadStack.Pop()
                }

                $expiredFrame = [PSCustomObject]@{
                    Id                = [guid]::NewGuid()
                    ThreadId          = [System.Environment]::CurrentManagedThreadId
                    PreviousRawState  = [uint32]2147483648
                    EffectiveRawState = [uint32]2147483649
                    Mode              = 'SystemOnly'
                    SourceCommand     = 'Start-Awake'
                    OperationName     = 'ExpiredTimer'
                    StartedAt         = (Get-Date).AddMinutes(-5)
                    TargetEndTime     = (Get-Date).AddSeconds(-5)
                }
                $threadStack.Push($expiredFrame)
                try {
                    $stExpired = Get-AwakeStatus
                    $stExpired.Remaining | Should -Be ([timespan]::Zero)
                }
                finally {
                    [void]$threadStack.Pop()
                }
            }
        }

        It 'Returns $false for Get-AwakeStatus -Quiet when only another OS process holds a wake lock' {
            Mock -ModuleName PSAwake Invoke-Win32GetSystemExecutionState { return [uint32]3 }

            (Get-AwakeStatus -Quiet) | Should -BeFalse
            (Get-AwakeStatus).IsAnyAwake | Should -BeTrue
        }
    }

    Context 'Argument Completers & Module OnRemove Cleanup' {
        It 'Completes -Minutes, -Hours, -Until, and -FilePath parameters via TabExpansion2' {
            $minComp = TabExpansion2 -inputScript 'awake -Minutes ' -cursorColumn 15
            $minComp.CompletionMatches.CompletionText | Should -Contain '30'

            $hrComp = TabExpansion2 -inputScript 'awake -Hours ' -cursorColumn 13
            $hrComp.CompletionMatches.CompletionText | Should -Contain '8'

            $untilComp = TabExpansion2 -inputScript 'awake -Until ' -cursorColumn 13
            $untilComp.CompletionMatches.Count | Should -BeGreaterOrEqual 3

            $compDir = Join-Path $TestDrive 'CompleterSandbox'
            New-Item -Path (Join-Path $compDir 'sub folder') -ItemType Directory -Force | Out-Null
            Set-Content -LiteralPath (Join-Path $compDir 'run.ps1') -Value "'ok'"
            Set-Content -LiteralPath (Join-Path $compDir 'my batch.cmd') -Value '@echo off'
            Set-Content -LiteralPath (Join-Path $compDir 'ignore.txt') -Value 'skip'
            Set-Content -LiteralPath (Join-Path -Path $compDir -ChildPath "job[1] O'Brien.ps1") -Value "'completed literal path'"
            Mock -ModuleName PSAwake Invoke-Win32SetExecutionState { return [uint32]2147483648 }

            Push-Location -LiteralPath $compDir
            try {
                $fpComp = TabExpansion2 -inputScript 'iawake -FilePath ' -cursorColumn 17
                $texts = $fpComp.CompletionMatches.CompletionText
                $texts | Should -Contain '.\run.ps1'
                $texts | Should -Contain "'.\my batch.cmd'"
                $texts | Should -Contain "'.\sub folder\'"
                $inputText = "iawake -FilePath '.\job["
                $literal = (TabExpansion2 -inputScript $inputText -cursorColumn $inputText.Length).CompletionMatches
                $match = $literal | Where-Object -Property ListItemText -EQ "job[1] O'Brien.ps1"
                $match.CompletionText | Should -BeExactly "'.\job[1] O''Brien.ps1'"
                $command = [scriptblock]::Create('iawake -Quiet -FilePath ' + $match.CompletionText)
                & $command | Should -BeExactly 'completed literal path'
                $texts | Should -Not -Contain '.\ignore.txt'
            }
            finally {
                Pop-Location
            }
        }

        It 'Clears active stack and restores thread state during module OnRemove' -Skip:($env:OS -ne 'Windows_NT') {
            Mock -ModuleName PSAwake Invoke-Win32SetExecutionState { return [uint32]2147483648 }
            InModuleScope PSAwake {
                Initialize-AwakeInterop
                $syntheticFrame = [PSCustomObject]@{
                    Id                = [guid]::NewGuid()
                    ThreadId          = [System.Environment]::CurrentManagedThreadId
                    PreviousRawState  = [uint32]2147483648
                    EffectiveRawState = [uint32]2147483649
                    Mode              = 'SystemOnly'
                    SourceCommand     = 'Start-Awake'
                    OperationName     = 'UnloadTest'
                    StartedAt         = Get-Date
                    TargetEndTime     = $null
                }
                (Get-AwakeThreadStack -Create).Push($syntheticFrame)
            }

            $mod = Get-Module -Name PSAwake
            & $mod.OnRemove

            InModuleScope PSAwake {
                (Get-AwakeThreadStack) | Should -BeNullOrEmpty
            }
        }

        It 'Rejects cross-thread Exit-AwakeState and invalid frame ownership tokens' {
            InModuleScope PSAwake {
                $foreignFrame = [PSCustomObject]@{
                    Id                = [guid]::NewGuid()
                    ThreadId          = ([System.Environment]::CurrentManagedThreadId + 99999)
                    PreviousRawState  = [uint32]2147483648
                    EffectiveRawState = [uint32]2147483649
                }

                $crossErr = $null
                try {
                    Exit-AwakeState -Frame $foreignFrame
                }
                catch {
                    $crossErr = $_
                }
                $crossErr | Should -Not -BeNullOrEmpty
                $crossErr.FullyQualifiedErrorId | Should -Be 'CrossThreadAwakeExit'

                $orphanFrame = [PSCustomObject]@{
                    Id                = [guid]::NewGuid()
                    ThreadId          = [System.Environment]::CurrentManagedThreadId
                    PreviousRawState  = [uint32]2147483648
                    EffectiveRawState = [uint32]2147483649
                }

                $ownerErr = $null
                try {
                    Exit-AwakeState -Frame $orphanFrame
                }
                catch {
                    $ownerErr = $_
                }
                $ownerErr | Should -Not -BeNullOrEmpty
                $ownerErr.FullyQualifiedErrorId | Should -Be 'InvalidAwakeFrameOwnership'
            }
        }
    }

    Context 'Concurrent Runspaces (Non-LIFO Global Order)' -Skip:($env:OS -ne 'Windows_NT') {
        It 'Isolates per-thread wake-lock stacks across concurrent runspaces exiting out of LIFO order' {
            $aEntered = [System.Threading.ManualResetEventSlim]::new($false)
            $bEntered = [System.Threading.ManualResetEventSlim]::new($false)
            $aExited = [System.Threading.ManualResetEventSlim]::new($false)
            $rsA = [runspacefactory]::CreateRunspace()
            $rsB = [runspacefactory]::CreateRunspace()
            $psA = [powershell]::Create()
            $psB = [powershell]::Create()

            try {
                $rsA.Open()
                $rsB.Open()
                $psA.Runspace = $rsA
                $psB.Runspace = $rsB

                $null = $psA.AddScript({
                        param($ManifestPath, $AEnteredEv, $BEnteredEv, $AExitedEv)
                        $ErrorActionPreference = 'Stop'
                        Import-Module -Name $ManifestPath -Force
                        $tid = [System.Environment]::CurrentManagedThreadId
                        try {
                            $inside = Invoke-WithAwake -DisplayOn -Quiet -Name 'RunspaceA' -ArgumentList @($AEnteredEv, $BEnteredEv) -ScriptBlock {
                                param($evA, $evB)
                                $st = Get-AwakeStatus
                                $evA.Set()
                                if (-not $evB.Wait(15000)) {
                                    throw 'Timed out waiting for RunspaceB to enter.'
                                }
                                return $st
                            }
                            $after = Get-AwakeStatus
                            return [PSCustomObject]@{
                                ThreadId     = $tid
                                InsideStatus = $inside
                                AfterStatus  = $after
                            }
                        }
                        finally {
                            $AEnteredEv.Set()
                            $AExitedEv.Set()
                        }
                    }).AddArgument($script:manifestPath).AddArgument($aEntered).AddArgument($bEntered).AddArgument($aExited)

                $null = $psB.AddScript({
                        param($ManifestPath, $AEnteredEv, $BEnteredEv, $AExitedEv)
                        $ErrorActionPreference = 'Stop'
                        Import-Module -Name $ManifestPath -Force
                        $tid = [System.Environment]::CurrentManagedThreadId
                        try {
                            if (-not $AEnteredEv.Wait(15000)) {
                                throw 'Timed out waiting for RunspaceA to enter.'
                            }
                            $inside = Invoke-WithAwake -Quiet -Name 'RunspaceB' -ArgumentList @($BEnteredEv, $AExitedEv) -ScriptBlock {
                                param($evB, $evAExit)
                                $beforeAExit = Get-AwakeStatus
                                $evB.Set()
                                if (-not $evAExit.Wait(15000)) {
                                    throw 'Timed out waiting for RunspaceA to exit.'
                                }
                                $afterAExit = Get-AwakeStatus
                                return [PSCustomObject]@{
                                    BeforeAExit = $beforeAExit
                                    AfterAExit  = $afterAExit
                                }
                            }
                            $after = Get-AwakeStatus
                            return [PSCustomObject]@{
                                ThreadId    = $tid
                                BeforeAExit = $inside.BeforeAExit
                                AfterAExit  = $inside.AfterAExit
                                AfterStatus = $after
                            }
                        }
                        finally {
                            $BEnteredEv.Set()
                        }
                    }).AddArgument($script:manifestPath).AddArgument($aEntered).AddArgument($bEntered).AddArgument($aExited)

                $handleA = $psA.BeginInvoke()
                $handleB = $psB.BeginInvoke()

                $resA = $psA.EndInvoke($handleA) | Select-Object -First 1
                $resB = $psB.EndInvoke($handleB) | Select-Object -First 1

                $psA.HadErrors | Should -BeFalse
                $psB.HadErrors | Should -BeFalse

                $resA.ThreadId | Should -Not -Be $resB.ThreadId

                $resA.InsideStatus.IsSessionActive | Should -BeTrue
                $resA.InsideStatus.NestingDepth    | Should -Be 1
                $resA.InsideStatus.SessionMode     | Should -Be 'System + Display'
                $resA.InsideStatus.OperationName   | Should -Be 'RunspaceA'
                $resA.AfterStatus.IsSessionActive  | Should -BeFalse
                $resA.AfterStatus.NestingDepth     | Should -Be 0

                $resB.BeforeAExit.IsSessionActive  | Should -BeTrue
                $resB.BeforeAExit.NestingDepth     | Should -Be 1
                $resB.BeforeAExit.SessionMode      | Should -Be 'SystemOnly'
                $resB.BeforeAExit.OperationName    | Should -Be 'RunspaceB'
                $resB.AfterAExit.IsSessionActive   | Should -BeTrue
                $resB.AfterAExit.NestingDepth      | Should -Be 1
                $resB.AfterAExit.SessionMode       | Should -Be 'SystemOnly'
                $resB.AfterStatus.IsSessionActive  | Should -BeFalse
                $resB.AfterStatus.NestingDepth     | Should -Be 0

                (Get-AwakeStatus).IsSessionActive  | Should -BeFalse
            }
            finally {
                $psA.Dispose()
                $psB.Dispose()
                $rsA.Dispose()
                $rsB.Dispose()
                $aEntered.Dispose()
                $bEntered.Dispose()
                $aExited.Dispose()
            }
        }
    }
}

Describe '13. Time, Timezone, DST, and Culture Edge Cases' {
    Context 'Cross-Timezone Runner Independence' {
        It 'Anchors time-only -Until to $Now date across offsets (<Label>)' -TestCases @(
            @{ Label = 'UTC-7 (GitHub runner regression)'; NowIso = '2026-12-13T18:00:00-07:00'; ExpectedOffset = '-07:00' }
            @{ Label = 'UTC+0'; NowIso = '2026-12-13T18:00:00+00:00'; ExpectedOffset = '00:00' }
            @{ Label = 'UTC+5:30 (IST)'; NowIso = '2026-12-13T18:00:00+05:30'; ExpectedOffset = '05:30' }
            @{ Label = 'UTC+14 (Line Islands)'; NowIso = '2026-12-13T18:00:00+14:00'; ExpectedOffset = '14:00' }
        ) {
            param($Label, $NowIso, $ExpectedOffset)
            $null = $Label
            InModuleScope PSAwake -Parameters @{ NowIso = $NowIso; ExpectedOffset = $ExpectedOffset } {
                $refNow = [datetimeoffset]::Parse($NowIso, [System.Globalization.CultureInfo]::InvariantCulture)
                $expectedSpan = [timespan]::Parse($ExpectedOffset, [System.Globalization.CultureInfo]::InvariantCulture)

                $rolled = Resolve-AwakeUntil -Until '17:00' -Now $refNow
                $rolled.Date   | Should -Be ([datetime]'2026-12-14').Date
                $rolled.Hour   | Should -Be 17
                $rolled.Offset | Should -Be $expectedSpan

                $sameDay = Resolve-AwakeUntil -Until '21:30' -Now $refNow
                $sameDay.Date   | Should -Be ([datetime]'2026-12-13').Date
                $sameDay.Hour   | Should -Be 21
                $sameDay.Minute | Should -Be 30
                $sameDay.Offset | Should -Be $expectedSpan
            }
        }
    }

    Context 'Midnight, Millisecond, and Year-End Boundaries' {
        It 'Handles 23:59:59.950 -> 00:00, exact midnight equality, and Dec 31 -> Jan 1 rollover' {
            InModuleScope PSAwake {
                $justBeforeMidnight = [datetimeoffset]'2026-12-13T23:59:59.950+00:00'
                $nextMidnight = Resolve-AwakeUntil -Until '00:00' -Now $justBeforeMidnight
                $nextMidnight | Should -Be ([datetimeoffset]'2026-12-14T00:00:00+00:00')
                ($nextMidnight - $justBeforeMidnight).TotalMilliseconds | Should -Be 50

                $exactMidnight = [datetimeoffset]'2026-12-14T00:00:00.000+00:00'
                $rolledMidnight = Resolve-AwakeUntil -Until '00:00' -Now $exactMidnight
                $rolledMidnight | Should -Be ([datetimeoffset]'2026-12-15T00:00:00+00:00')

                $yearEnd = [datetimeoffset]'2026-12-31T23:45:00-07:00'
                $newYear = Resolve-AwakeUntil -Until '00:15' -Now $yearEnd
                $newYear | Should -Be ([datetimeoffset]'2027-01-01T00:15:00-07:00')
            }
        }
    }

    Context 'Leap Year and Invalid Calendar/Clock Values' {
        It 'Rolls correctly across Feb 28/29 in leap and non-leap years' {
            InModuleScope PSAwake {
                $leapFeb28 = Resolve-AwakeUntil -Until '01:00' -Now ([datetimeoffset]'2028-02-28T23:00:00Z')
                $leapFeb28.Date | Should -Be ([datetime]'2028-02-29').Date

                $leapFeb29 = Resolve-AwakeUntil -Until '01:00' -Now ([datetimeoffset]'2028-02-29T23:00:00Z')
                $leapFeb29.Date | Should -Be ([datetime]'2028-03-01').Date

                $nonLeapFeb28 = Resolve-AwakeUntil -Until '01:00' -Now ([datetimeoffset]'2026-02-28T23:00:00Z')
                $nonLeapFeb28.Date | Should -Be ([datetime]'2026-03-01').Date
            }
        }

        It 'Rejects incomplete and invalid calendar or clock strings with InvalidUntilFormat (<BadInput>)' -TestCases @(
            @{ BadInput = '2026-02-29 12:00' }
            @{ BadInput = '2099-01-01' }
            @{ BadInput = '2099-01-01Z' }
            @{ BadInput = '17:00Z' }
            @{ BadInput = '17:00 -07:00' }
            @{ BadInput = 'February 14 17:00' }
            @{ BadInput = '25:00' }
            @{ BadInput = '13:30 PM' }
        ) {
            param($BadInput)
            InModuleScope PSAwake -Parameters @{ BadInput = $BadInput } {
                $err = $null
                try {
                    $null = Resolve-AwakeUntil -Until $BadInput -Now ([datetimeoffset]'2026-02-01T10:00:00Z')
                }
                catch {
                    $err = $_
                }
                $err | Should -Not -BeNullOrEmpty
                $err.FullyQualifiedErrorId | Should -Be 'InvalidUntilFormat'
            }
        }
    }

    Context 'ISO-8601 Explicit UTC (Z) and Numeric Offset (+/-HH:mm) Parsing' {
        It 'Compares instants accurately across UTC and explicit offsets' {
            InModuleScope PSAwake {
                $refNow = [datetimeoffset]'2026-12-13T18:00:00-07:00'

                $futureUtc = Resolve-AwakeUntil -Until '2026-12-14T02:00:00Z' -Now $refNow
                ($futureUtc.UtcDateTime - $refNow.UtcDateTime).TotalHours | Should -Be 1
                $futureUtc | Should -Be ([datetimeoffset]'2026-12-13T19:00:00-07:00')

                $futureOffset = Resolve-AwakeUntil -Until '2026-12-14T07:30:00+05:30' -Now $refNow
                ($futureOffset.UtcDateTime - $refNow.UtcDateTime).TotalHours | Should -Be 1
                $futureOffset | Should -Be ([datetimeoffset]'2026-12-13T19:00:00-07:00')

                $pastErr = $null
                try {
                    $null = Resolve-AwakeUntil -Until '2026-12-14T00:30:00Z' -Now $refNow
                }
                catch {
                    $pastErr = $_
                }
                $pastErr | Should -Not -BeNullOrEmpty
                $pastErr.FullyQualifiedErrorId | Should -Be 'PastUntilTimestamp'
            }
        }
    }

    Context 'DST Transitions (Mountain Standard Time)' -Skip:($env:OS -ne 'Windows_NT') {
        It 'Rejects spring-forward gap times with InvalidDstUntilTime and preserves wall-clock hour across fall-back' {
            InModuleScope PSAwake {
                $mst = [System.TimeZoneInfo]::FindSystemTimeZoneById('Mountain Standard Time')

                $gapErr = $null
                try {
                    $null = Resolve-AwakeUntil -Until '2026-03-08 02:30' -Now ([datetimeoffset]'2026-03-08T01:00:00-07:00') -TimeZone $mst
                }
                catch {
                    $gapErr = $_
                }
                $gapErr | Should -Not -BeNullOrEmpty
                $gapErr.FullyQualifiedErrorId | Should -Be 'InvalidDstUntilTime'

                $timeOnlyGapErr = $null
                try {
                    $null = Resolve-AwakeUntil -Until '02:30' -Now ([datetimeoffset]'2026-03-08T01:30:00-07:00') -TimeZone $mst
                }
                catch {
                    $timeOnlyGapErr = $_
                }
                $timeOnlyGapErr | Should -Not -BeNullOrEmpty
                $timeOnlyGapErr.FullyQualifiedErrorId | Should -Be 'InvalidDstUntilTime'

                $afterGap = [datetimeoffset]'2026-03-08T04:00:00-06:00'
                $rolled = Resolve-AwakeUntil -Until '02:30' -Now $afterGap -TimeZone $mst
                $rolled | Should -Be ([datetimeoffset]'2026-03-09T02:30:00-06:00')
                $rolled.Offset | Should -Be ([timespan]::FromHours(-6))

                $priorEvening = [datetimeoffset]'2026-03-07T18:00:00-07:00'
                {
                    Resolve-AwakeUntil -Until '02:30' -Now $priorEvening -TimeZone $mst
                } | Should -Throw -ErrorId 'InvalidDstUntilTime'
                {
                    Resolve-AwakeUntil -Until '2026-03-08 02:30' -Now $afterGap -TimeZone $mst
                } | Should -Throw -ErrorId 'InvalidDstUntilTime'

                $preFallBack = [datetimeoffset]'2026-10-31T18:00:00-06:00'
                $nextDay5pm = Resolve-AwakeUntil -Until '17:00' -Now $preFallBack -TimeZone $mst
                $nextDay5pm | Should -Be ([datetimeoffset]'2026-11-01T17:00:00-07:00')
                $nextDay5pm.Hour   | Should -Be 17
                $nextDay5pm.Offset | Should -Be ([timespan]::FromHours(-7))

                # Cross-date boundary: 2026-12-14T02:00:00Z is still 2026-12-13 19:00 in Mountain Standard Time (-07:00)
                $utcNextDayNow = [datetimeoffset]'2026-12-14T02:00:00Z'
                $mstSameEvening = Resolve-AwakeUntil -Until '21:00' -Now $utcNextDayNow -TimeZone $mst
                $mstSameEvening | Should -Be ([datetimeoffset]'2026-12-13T21:00:00-07:00')

                $mstNextAfternoon = Resolve-AwakeUntil -Until '17:00' -Now $utcNextDayNow -TimeZone $mst
                $mstNextAfternoon | Should -Be ([datetimeoffset]'2026-12-14T17:00:00-07:00')
            }
        }

        It 'Uses the deadline offset on the public path during fall-back (<UntilValue>)' -TestCases @(
            @{ UntilValue = '17:00' }
            @{ UntilValue = '2026-11-02T00:00:00Z' }
        ) {
            param($UntilValue)
            Mock -ModuleName PSAwake Get-AwakeNow { return [datetimeoffset]'2026-11-01T01:30:00-06:00' }
            Mock -ModuleName PSAwake Get-AwakeLocalTimeZone { return [System.TimeZoneInfo]::FindSystemTimeZoneById('Mountain Standard Time') }
            Mock -ModuleName PSAwake Initialize-AwakeInterop {}
            Mock -ModuleName PSAwake Invoke-Win32SetExecutionState { return [uint32]2147483648 }
            Mock -ModuleName PSAwake Write-AwakeInfo {}
            Mock -ModuleName PSAwake Start-Sleep { throw 'End test after deadline banner' }
            $waitError = $null
            try {
                Start-Awake -Until $UntilValue -NoProgress
            }
            catch {
                $waitError = $_
            }
            $waitError | Should -Not -BeNullOrEmpty
            $waitError.Exception.Message | Should -BeLike '*End test after deadline banner*'
            Should -Invoke -ModuleName PSAwake Write-AwakeInfo -Times 1 -Exactly -ParameterFilter {
                $Message -like 'Awake*' -and $Message -match '2026-11-01 17:00:00 -07:00'
            }
        }

        It 'Chooses the first future occurrence for a repeated clock time and standard time for a full local timestamp' {
            InModuleScope PSAwake {
                $zone = [System.TimeZoneInfo]::FindSystemTimeZoneById('Mountain Standard Time')
                $first = Resolve-AwakeUntil -Until '01:45' -Now ([datetimeoffset]'2026-11-01T01:30:00-06:00') -TimeZone $zone
                $second = Resolve-AwakeUntil -Until '01:45' -Now ([datetimeoffset]'2026-11-01T01:50:00-06:00') -TimeZone $zone
                $tomorrow = Resolve-AwakeUntil -Until '01:45' -Now ([datetimeoffset]'2026-11-01T01:50:00-07:00') -TimeZone $zone
                $full = Resolve-AwakeUntil -Until '2026-11-01 01:45' -Now ([datetimeoffset]'2026-11-01T01:30:00-06:00') -TimeZone $zone
                $first.UtcDateTime | Should -Be ([datetimeoffset]'2026-11-01T07:45:00Z').UtcDateTime
                $second.UtcDateTime | Should -Be ([datetimeoffset]'2026-11-01T08:45:00Z').UtcDateTime
                $tomorrow.UtcDateTime | Should -Be ([datetimeoffset]'2026-11-02T08:45:00Z').UtcDateTime
                $full.UtcDateTime | Should -Be $second.UtcDateTime
            }
        }

        # TIM-03: FR-06.7
        It 'TIM-03 Keeps a 1-hour Start-Awake countdown accurate across a DST fall-back clock jump' {
            # Sequence: 01:30 MDT (-06:00) -> 01:00 MST (-07:00, +30 real min) -> 01:30 MST (-07:00, +60 real min)
            $script:dstTicks = @(
                [datetimeoffset]'2026-11-01T01:30:00-06:00',
                [datetimeoffset]'2026-11-01T01:00:00-07:00',
                [datetimeoffset]'2026-11-01T01:30:00-07:00'
            )
            $script:dstIndex = 0
            $script:sleepCount = 0

            Mock -ModuleName PSAwake Initialize-AwakeInterop {}
            Mock -ModuleName PSAwake Invoke-Win32SetExecutionState { return [uint32]2147483648 }
            Mock -ModuleName PSAwake Get-AwakeNow { return $script:dstTicks[$script:dstIndex] }
            Mock -ModuleName PSAwake Get-AwakeMonotonicTime { return (1800 * $script:dstIndex) }
            Mock -ModuleName PSAwake Start-Sleep {
                $script:sleepCount++
                if ($script:dstIndex -lt ($script:dstTicks.Length - 1)) {
                    $script:dstIndex++
                }
            }

            Start-Awake -Hours 1 -NoProgress -Quiet

            $script:sleepCount | Should -Be 2
        }
    }

    Context 'Non-US Culture and Calendar Resilience' {
        It 'Formats and parses deterministically under culture <CultureName>' -TestCases @(
            @{ CultureName = 'en-GB' }
            @{ CultureName = 'fi-FI' }
            @{ CultureName = 'de-DE' }
            @{ CultureName = 'ar-SA' }
        ) {
            param($CultureName)
            $origCulture = [System.Threading.Thread]::CurrentThread.CurrentCulture
            $origUiCulture = [System.Threading.Thread]::CurrentThread.CurrentUICulture
            try {
                $targetCulture = [System.Globalization.CultureInfo]::GetCultureInfo($CultureName)
                [System.Threading.Thread]::CurrentThread.CurrentCulture = $targetCulture
                [System.Threading.Thread]::CurrentThread.CurrentUICulture = $targetCulture

                InModuleScope PSAwake {
                    Format-AwakeDuration -Duration ([timespan]::new(1, 2, 3, 4)) | Should -Be '1d 02:03:04'

                    $refNow = [datetimeoffset]'2026-12-13T12:00:00+00:00'
                    $isoTarget = Resolve-AwakeUntil -Until '2027-02-01 17:00' -Now $refNow
                    $isoTarget.Year  | Should -Be 2027
                    $isoTarget.Month | Should -Be 2
                    $isoTarget.Day   | Should -Be 1
                    $isoTarget.Hour  | Should -Be 17

                    $localDateTime = [datetime]::new(2027, 2, 14, 17, 30, 0)
                    $localized = $localDateTime.ToString('g', [System.Globalization.CultureInfo]::CurrentCulture)
                    $localizedTarget = Resolve-AwakeUntil -Until $localized -Now $refNow -TimeZone ([System.TimeZoneInfo]::Utc)
                    $localizedTarget.DateTime | Should -Be $localDateTime

                    $ampmTarget = Resolve-AwakeUntil -Until '5:30 PM' -Now $refNow
                    $ampmTarget.Hour   | Should -Be 17
                    $ampmTarget.Minute | Should -Be 30
                }

                $script:cultureClock = [datetimeoffset]'2026-12-13T12:00:00+00:00'
                Mock -ModuleName PSAwake Initialize-AwakeInterop {}
                Mock -ModuleName PSAwake Invoke-Win32SetExecutionState { return [uint32]2147483648 }
                $script:elapsedSeconds = 0
                Mock -ModuleName PSAwake Get-AwakeNow { return $script:cultureClock }
                Mock -ModuleName PSAwake Get-AwakeLocalTimeZone { return [System.TimeZoneInfo]::Utc }
                Mock -ModuleName PSAwake Get-AwakeMonotonicTime { return $script:elapsedSeconds }
                Mock -ModuleName PSAwake Start-Sleep { $script:elapsedSeconds += 5 }

                $cultureInfo = $null
                Start-Awake -Seconds 2 -NoProgress -InformationAction SilentlyContinue -InformationVariable cultureInfo
                $cultureInfo[0].MessageData | Should -Match '\(estimated end 2026-12-13 12:00:02 \+00:00\)'

                $statusObj = [PSCustomObject]@{
                    PSTypeName        = 'PSAwake.Status'
                    ProcessId         = $PID
                    IsSessionActive   = $true
                    NestingDepth      = 1
                    SessionMode       = 'SystemOnly'
                    SourceCommand     = 'Start-Awake'
                    OperationName     = 'CultureCheck'
                    StartedAt         = ([datetimeoffset]'2026-12-13T12:00:00+00:00').LocalDateTime
                    TargetEndTime     = ([datetimeoffset]'2026-12-14T14:00:00+00:00').LocalDateTime
                    Remaining         = [timespan]::FromHours(26)
                    OSSystemRequired  = $true
                    OSDisplayRequired = $false
                    OSAwayMode        = $false
                }

                $statusObj.RemainingFormatted | Should -Be '1d 02:00:00'
            }
            finally {
                [System.Threading.Thread]::CurrentThread.CurrentCulture = $origCulture
                [System.Threading.Thread]::CurrentThread.CurrentUICulture = $origUiCulture
            }
        }
    }
}

Describe '18. Wake lifecycle: monotonic timing, lock-aware display and process binding' {
    BeforeEach {
        $script:awakeClock = [datetimeoffset]'2026-12-21T12:00:00+00:00'
        $script:awakeElapsed = 0
        $script:awakeHistory = [System.Collections.Generic.List[uint32]]::new()
        $script:awakeNativeFlags = [uint32]2147483648
        Mock -ModuleName PSAwake Initialize-AwakeInterop {}
        Mock -ModuleName PSAwake Get-AwakeNow { return $script:awakeClock }
        Mock -ModuleName PSAwake Get-AwakeMonotonicTime { return $script:awakeElapsed }
        Mock -ModuleName PSAwake Invoke-Win32GetSystemExecutionState { return ($script:awakeNativeFlags -band 3) }
        Mock -ModuleName PSAwake Invoke-Win32SetExecutionState {
            $script:awakeHistory.Add($RawFlags)
            $prior = $script:awakeNativeFlags
            $script:awakeNativeFlags = $RawFlags
            return $prior
        }
        Mock -ModuleName PSAwake Start-Sleep { $script:awakeElapsed++ }
    }

    Context 'WTS lock-state fallback diagnostics' {
        It 'Reports a failed WTS query on Verbose and Debug without adding success output' {
            Mock -ModuleName PSAwake Invoke-Win32QuerySessionLockState {
                return [pscustomobject]@{ State = -1; BytesReturned = $null; Win32Error = 5; FailureReason = 'QueryFailed' }
            }

            InModuleScope PSAwake {
                $VerbosePreference = 'Continue'
                $DebugPreference = 'Continue'
                $successOutput = @(Get-AwakeSessionLockState 4>$null 5>$null)
                $successOutput.Count | Should -Be 1
                $successOutput[0] | Should -BeOfType ([int])
                $successOutput[0] | Should -Be -1

                $records = @(Get-AwakeSessionLockState 4>&1 5>&1)
                $records.Count | Should -Be 3
                $records[0] | Should -BeOfType ([System.Management.Automation.VerboseRecord])
                $records[1] | Should -BeOfType ([System.Management.Automation.DebugRecord])
                $records[0].Message | Should -BeLike '*class 25*Reason=QueryFailed; BytesReturned=Unavailable; Win32Error=5.*Citrix, VMware, or nested RDP*'
                $records[1].Message | Should -BeExactly $records[0].Message
                $records[2] | Should -Be -1
            }
        }

        It 'Reports the malformed buffer size without attributing a stale Win32 error' {
            Mock -ModuleName PSAwake Invoke-Win32QuerySessionLockState {
                return [pscustomobject]@{ State = -1; BytesReturned = 8; Win32Error = $null; FailureReason = 'BufferTooSmall' }
            }

            InModuleScope PSAwake {
                $DebugPreference = 'SilentlyContinue'
                $records = @(Get-AwakeSessionLockState -Verbose 4>&1)
                $records.Count | Should -Be 2
                $records[0] | Should -BeOfType ([System.Management.Automation.VerboseRecord])
                $records[0].Message | Should -BeLike '*Reason=BufferTooSmall; BytesReturned=8; Win32Error=NotApplicable.*'
                $records[1] | Should -Be -1
            }
        }

        It 'Returns a valid lock state without verbose or debug records' {
            Mock -ModuleName PSAwake Invoke-Win32QuerySessionLockState {
                return [pscustomobject]@{ State = 0; BytesReturned = 240; Win32Error = $null; FailureReason = $null }
            }

            InModuleScope PSAwake {
                $VerbosePreference = 'Continue'
                $DebugPreference = 'Continue'
                $records = @(Get-AwakeSessionLockState 4>&1 5>&1)
                $records.Count | Should -Be 1
                $records[0] | Should -BeOfType ([int])
                $records[0] | Should -Be 0
            }
        }
    }

    # TIM-02: FR-02.4, FR-06.7
    It 'TIM-02 Measures a fixed duration independently from a backward or forward wall-clock step' {
        Mock -ModuleName PSAwake Start-Sleep {
            $script:awakeElapsed++
            if ($script:awakeElapsed -gt 3) { throw 'Fixed duration did not expire on schedule.' }
            $script:awakeClock = $script:awakeClock.AddHours($(if ($script:awakeElapsed -eq 1) { -2 } else { 4 }))
        }
        Start-Awake -Seconds 3 -Quiet -NoProgress
        $script:awakeElapsed | Should -Be 3
        ($script:awakeHistory -join ',') | Should -Be '2147483649,2147483648'
    }

    # TIM-04: FR-05.4
    It 'TIM-04 Uses monotonic remaining time in status after backward and forward wall-clock steps' {
        $script:remainingSamples = [System.Collections.Generic.List[double]]::new()
        Mock -ModuleName PSAwake Start-Sleep {
            $script:awakeElapsed++
            if ($script:awakeElapsed -gt 3) { throw 'Fixed duration did not expire on schedule.' }
            $script:awakeClock = $script:awakeClock.AddHours($(if ($script:awakeElapsed -eq 1) { -1 } else { 2 }))
            $script:remainingSamples.Add((Get-AwakeStatus).Remaining.TotalSeconds)
        }
        Start-Awake -Seconds 3 -Quiet -NoProgress
        ($script:remainingSamples -join ',') | Should -Be '2,1,0'
    }

    It 'Samples elapsed and remaining together and keeps saved status unchanged' {
        $script:savedAwakeStatus = $null
        Mock -ModuleName PSAwake Start-Sleep {
            $script:awakeElapsed++
            if ($script:awakeElapsed -eq 1) { $script:savedAwakeStatus = Get-AwakeStatus }
            if ($script:awakeElapsed -gt 3) { throw 'Fixed duration did not expire on schedule.' }
        }
        Start-Awake -Seconds 3 -Quiet -NoProgress
        $script:savedAwakeStatus.Elapsed.TotalSeconds | Should -Be 1
        $script:savedAwakeStatus.Remaining.TotalSeconds | Should -Be 2
        (Get-AwakeStatus).Elapsed | Should -BeNullOrEmpty
    }

    # TIM-05: FR-02.4, FR-05.4, FR-06.7
    It 'TIM-05 Tracks Remaining and expires at the resolved absolute deadline' {
        $script:wallSteps = @(0.25, -1.25, 5.25)
        $script:remainingSamples = [System.Collections.Generic.List[double]]::new()
        Mock -ModuleName PSAwake Start-Sleep {
            if ($script:awakeElapsed -ge $script:wallSteps.Count) { throw 'Absolute deadline did not expire on schedule.' }
            $script:awakeClock = ([datetimeoffset]'2026-12-21T12:00:00Z').AddSeconds($script:wallSteps[$script:awakeElapsed])
            $script:awakeElapsed++
            $script:remainingSamples.Add((Get-AwakeStatus).Remaining.TotalSeconds)
        }

        Start-Awake -Until '2026-12-21T07:00:05-05:00' -Quiet -NoProgress
        ($script:remainingSamples -join ',') | Should -Be '5,7,0'
        ($script:awakeHistory -join ',') | Should -Be '2147483649,2147483648'
    }

    It 'Drops and reapplies only display on lock and unlock, without resetting the timer' {
        $script:lockSequence = @(1, 0, -1, 1)
        Mock -ModuleName PSAwake Get-AwakeSessionLockState { return $script:lockSequence[$script:awakeElapsed] }
        Start-Awake -Seconds 4 -DisplayOn -AllowDisplayOffWhileLocked -Quiet -NoProgress
        ($script:awakeHistory -join ',') | Should -Be '2147483651,2147483649,2147483651,2147483648'
        $script:awakeElapsed | Should -Be 4
    }

    It 'Starts locked, preserves an outer display request, and restores its outer state' {
        Mock -ModuleName PSAwake Get-AwakeSessionLockState { return 0 }
        Invoke-WithAwake -DisplayOn -Quiet {
            Start-Awake -Seconds 2 -DisplayOn -AllowDisplayOffWhileLocked -Quiet -NoProgress
            (Get-AwakeStatus).SessionMode | Should -Be 'System + Display'
        }
        ($script:awakeHistory -join ',') | Should -Be '2147483651,2147483651,2147483651,2147483648'
    }

    It 'Does not acquire display if started locked, or reacquire it after the deadline' {
        Mock -ModuleName PSAwake Get-AwakeSessionLockState { return [int]($script:awakeElapsed -ge 1) }
        Start-Awake -Seconds 1 -DisplayOn -AllowDisplayOffWhileLocked -Quiet -NoProgress
        ($script:awakeHistory -join ',') | Should -Be '2147483649,2147483648'
        Should -Invoke -ModuleName PSAwake Get-AwakeSessionLockState -Times 1 -Exactly
    }

    It 'Requires DisplayOn and rejects its own PID or a combination of PID and duration' {
        { Start-Awake -AllowDisplayOffWhileLocked -WhatIf } | Should -Throw '*requires -DisplayOn*'
        { Start-Awake -ProcessId $PID -WhatIf } | Should -Throw '*own PowerShell host*'
        { Start-Awake -ProcessId 42 -Seconds 1 -WhatIf } | Should -Throw
        Should -Invoke -ModuleName PSAwake Initialize-AwakeInterop -Times 0 -Exactly
    }

    It 'Waits on the opened process handle, then restores state and disposes the handle' {
        $script:awakeTestHandle = [Microsoft.Win32.SafeHandles.SafeWaitHandle]::new([IntPtr]1, $false)
        Mock -ModuleName PSAwake Open-AwakeProcessHandle { return $script:awakeTestHandle }
        Mock -ModuleName PSAwake Test-AwakeProcessExited { return ($script:awakeElapsed -ge 2) }
        $otherProcessId = if ($PID -eq 42) { 43 } else { 42 }
        Start-Awake -ProcessId $otherProcessId -Quiet
        ($script:awakeHistory -join ',') | Should -Be '2147483649,2147483648'
        $script:awakeElapsed | Should -Be 2
        $script:awakeTestHandle.IsClosed | Should -BeTrue
        Should -Invoke -ModuleName PSAwake Open-AwakeProcessHandle -Times 1 -Exactly
    }

    It 'Disposes an already exited target without acquiring a wake request' {
        $script:awakeTestHandle = [Microsoft.Win32.SafeHandles.SafeWaitHandle]::new([IntPtr]1, $false)
        Mock -ModuleName PSAwake Open-AwakeProcessHandle { return $script:awakeTestHandle }
        Mock -ModuleName PSAwake Test-AwakeProcessExited { return $true }
        $otherProcessId = if ($PID -eq 42) { 43 } else { 42 }
        { Start-Awake -ProcessId $otherProcessId -Quiet } | Should -Throw '*already exited*'
        $script:awakeHistory.Count | Should -Be 0
        $script:awakeTestHandle.IsClosed | Should -BeTrue
    }

    It 'Does not acquire a wake request when the process exits during the initial lock query' {
        $script:awakeTestHandle = [Microsoft.Win32.SafeHandles.SafeWaitHandle]::new([IntPtr]1, $false)
        $script:targetExited = $false
        Mock -ModuleName PSAwake Open-AwakeProcessHandle { return $script:awakeTestHandle }
        Mock -ModuleName PSAwake Test-AwakeProcessExited { return $script:targetExited }
        Mock -ModuleName PSAwake Get-AwakeSessionLockState { $script:targetExited = $true; return 1 }

        $otherProcessId = if ($PID -eq 42) { 43 } else { 42 }
        { Start-Awake -ProcessId $otherProcessId -DisplayOn -AllowDisplayOffWhileLocked -Quiet } |
            Should -Throw '*already exited*'
        $script:awakeHistory.Count | Should -Be 0
        $script:awakeTestHandle.IsClosed | Should -BeTrue
    }

    # PROC-01: FR-02.1, FR-02.3
    It 'PROC-01 Does not re-enable display when the target process exits during the unlock query' {
        $script:awakeTestHandle = [Microsoft.Win32.SafeHandles.SafeWaitHandle]::new([IntPtr]1, $false)
        $script:targetExited = $false
        Mock -ModuleName PSAwake Open-AwakeProcessHandle { return $script:awakeTestHandle }
        Mock -ModuleName PSAwake Test-AwakeProcessExited { return $script:targetExited }
        Mock -ModuleName PSAwake Get-AwakeSessionLockState {
            if ($script:awakeElapsed -eq 0) { return 0 }
            $script:targetExited = $true
            return 1
        }

        $otherProcessId = if ($PID -eq 42) { 43 } else { 42 }
        Start-Awake -ProcessId $otherProcessId -DisplayOn -AllowDisplayOffWhileLocked -Quiet
        ($script:awakeHistory -join ',') | Should -Be '2147483649,2147483648'
        $script:awakeElapsed | Should -Be 1
        $script:awakeTestHandle.IsClosed | Should -BeTrue
    }

    # RST-01: FR-04.4
    It 'RST-01 Retries a transient restore failure and never leaves a stale frame' {
        $script:restoreAttempts = 0
        Mock -ModuleName PSAwake Invoke-Win32SetExecutionState {
            $script:awakeHistory.Add($RawFlags)
            $script:restoreAttempts++
            if ($script:restoreAttempts -eq 2) { return [uint32]0 }
            return [uint32]2147483648
        }
        Start-Awake -Seconds 1 -Quiet -NoProgress
        ($script:awakeHistory -join ',') | Should -Be '2147483649,2147483648,2147483648'
        (Get-AwakeStatus).IsSessionActive | Should -BeFalse
    }

    # RST-02: FR-04.4, FR-05.2
    It 'RST-02 Reports continued restore failure and recovers before the next same-thread acquisition' {
        Mock -ModuleName PSAwake Invoke-Win32SetExecutionState {
            $script:awakeHistory.Add($RawFlags)
            if ($script:awakeHistory.Count -in @(2, 3)) { return [uint32]0 }
            $prior = $script:awakeNativeFlags
            $script:awakeNativeFlags = $RawFlags
            return $prior
        }

        $diagnostic = Start-Awake -Seconds 1 -Quiet -NoProgress 2>&1
        $failedCalls = $script:awakeHistory -join ','
        $pendingMode = (Get-AwakeStatus).SessionMode
        $pendingQuiet = Get-AwakeStatus -Quiet
        $recovered = Invoke-WithAwake -Quiet -DisplayOn { 'recovered' }

        $diagnostic | Should -BeOfType ([System.Management.Automation.ErrorRecord])
        $diagnostic.FullyQualifiedErrorId | Should -Match '^RestoreExecutionStateFailed(,|$)'
        $failedCalls | Should -Be '2147483649,2147483648,2147483648'
        $pendingMode | Should -Be 'Restore pending'
        $pendingQuiet | Should -BeTrue
        $recovered | Should -Be 'recovered'
        ($script:awakeHistory -join ',') | Should -Be '2147483649,2147483648,2147483648,2147483648,2147483651,2147483648'
        (Get-AwakeStatus -Quiet) | Should -BeFalse
    }

    # RST-03: FR-04.4
    It 'RST-03 Lets an outer finally restore the baseline after inner cleanup was unresolved' {
        $script:nativeCalls = 0
        Mock -ModuleName PSAwake Invoke-Win32SetExecutionState {
            $script:nativeCalls++
            if ($script:nativeCalls -in @(3, 4)) { return [uint32]0 }
            return [uint32]2147483648
        }
        Invoke-WithAwake -Quiet {
            Invoke-WithAwake -Quiet {} 2>$null
            (Get-AwakeStatus).SessionMode | Should -Be 'Restore pending'
        }
        $script:nativeCalls | Should -Be 5
        (Get-AwakeStatus).IsSessionActive | Should -BeFalse
    }

    # TIM-06: FR-02.4, FR-06.7
    It 'TIM-06 Does not re-enable display when an absolute deadline passes during the unlock query' {
        Mock -ModuleName PSAwake Get-AwakeSessionLockState {
            if ($script:awakeElapsed -eq 0) { return 0 }
            $script:awakeClock = $script:awakeClock.AddSeconds(10)
            return 1
        }
        Start-Awake -Until '2026-12-21T12:00:05Z' -DisplayOn -AllowDisplayOffWhileLocked -Quiet -NoProgress
        $script:awakeElapsed | Should -Be 1
        ($script:awakeHistory -join ',') | Should -Be '2147483649,2147483648'
        Should -Invoke -ModuleName PSAwake Get-AwakeSessionLockState -Times 2 -Exactly -Scope It
    }

    # TIM-07: FR-02.4, FR-06.7
    It 'TIM-07 Caps a fractional -Until sleep with lock-aware display <LockAware>' -TestCases @(
        @{ LockAware = $false }
        @{ LockAware = $true }
    ) {
        param($LockAware)
        Mock -ModuleName PSAwake Get-AwakeSessionLockState { return 1 }
        Mock -ModuleName PSAwake Start-Sleep { $script:awakeClock = $script:awakeClock.AddSeconds(1) }

        Start-Awake -Until '2026-12-21T12:00:00.250Z' -DisplayOn -AllowDisplayOffWhileLocked:$LockAware -Quiet -NoProgress

        Should -Invoke -ModuleName PSAwake Start-Sleep -Times 1 -Exactly -Scope It
        Should -Invoke -ModuleName PSAwake Start-Sleep -Times 1 -Exactly -Scope It -ParameterFilter { $Milliseconds -eq 250 }
        ($script:awakeHistory -join ',') | Should -Be '2147483651,2147483648'
    }

    # TIM-08: FR-02.4
    It 'TIM-08 Does not sleep when progress rendering consumes the rest of a fixed duration' {
        Mock -ModuleName PSAwake Write-Progress {
            if (-not $PesterBoundParameters.ContainsKey('Completed')) {
                $script:awakeElapsed = 1
            }
        }

        Start-Awake -Seconds 1 -Quiet

        Should -Invoke -ModuleName PSAwake Start-Sleep -Times 0 -Exactly -Scope It
        Should -Invoke -ModuleName PSAwake Write-Progress -Times 1 -Exactly -Scope It -ParameterFilter { $Completed }
        ($script:awakeHistory -join ',') | Should -Be '2147483649,2147483648'
    }

    It 'Restores the original flags when Windows rejects a lock-triggered display change' {
        Mock -ModuleName PSAwake Get-AwakeSessionLockState { return [int]($script:awakeElapsed -eq 0) }
        Mock -ModuleName PSAwake Invoke-Win32SetExecutionState {
            $script:awakeHistory.Add($RawFlags)
            if ($RawFlags -eq 2147483649) { return [uint32]0 }
            $prior = $script:awakeNativeFlags
            $script:awakeNativeFlags = $RawFlags
            return $prior
        }
        { Start-Awake -Seconds 3 -DisplayOn -AllowDisplayOffWhileLocked -Quiet -NoProgress } |
            Should -Throw '*Failed to change the Windows display wake request*'
        ($script:awakeHistory -join ',') | Should -Be '2147483651,2147483649,2147483648'
        (Get-AwakeStatus).IsSessionActive | Should -BeFalse
    }

    It 'Retains unresolved acquisition rollback and recovers it before taking another request' {
        $script:awakeNativeFlags = [uint32]2147483650
        Mock -ModuleName PSAwake Invoke-Win32SetExecutionState {
            $script:awakeHistory.Add($RawFlags)
            if ($script:awakeHistory.Count -in @(2, 3)) { return [uint32]0 }
            $prior = $script:awakeNativeFlags
            $script:awakeNativeFlags = $RawFlags
            return $prior
        }
        try {
            { Invoke-WithAwake -Quiet {} } | Should -Throw '*Rollback to*Cleanup is pending*'
            (Get-AwakeStatus).SessionMode | Should -Be 'Restore pending'
        }
        finally {
            Invoke-WithAwake -DisplayOn -Quiet {}
        }
        ($script:awakeHistory -join ',') | Should -Be '2147483649,2147483651,2147483650,2147483650,2147483651,2147483650'
        $script:awakeNativeFlags | Should -Be ([uint32]2147483650)
        (Get-AwakeStatus).IsSessionActive | Should -BeFalse
    }

    It 'Preserves the primary wait failure if the final progress update also fails' {
        Mock -ModuleName PSAwake Start-Sleep { throw 'Primary wait failure' }
        Mock -ModuleName PSAwake Write-Progress {}
        Mock -ModuleName PSAwake Write-Progress { throw 'Secondary progress failure' } -ParameterFilter { $Completed }
        { Start-Awake -Seconds 1 -Quiet -ErrorAction Stop 2>$null } | Should -Throw '*Primary wait failure*'
        Should -Invoke -ModuleName PSAwake Write-Progress -Times 1 -Exactly -Scope It -ParameterFilter { $Completed }
        ($script:awakeHistory -join ',') | Should -Be '2147483649,2147483648'
        (Get-AwakeStatus).IsSessionActive | Should -BeFalse
    }

    It 'Restores state before attempting the final progress update' {
        Mock -ModuleName PSAwake Write-Progress {}
        Mock -ModuleName PSAwake Write-Progress { throw 'Progress renderer failed' } -ParameterFilter { $Completed }
        { Start-Awake -Seconds 1 -Quiet } | Should -Throw '*Progress renderer failed*'
        ($script:awakeHistory -join ',') | Should -Be '2147483649,2147483648'
        (Get-AwakeStatus).IsSessionActive | Should -BeFalse
    }
}

Describe '19. Brokered launch tracking' {
    BeforeAll {
        function Get-LaunchTestProcess {
            param([int]$ProcessId, [int]$SessionId, [string]$ProcessName, [datetime]$StartUtc)
            $process = [pscustomobject]@{
                Id = $ProcessId; SessionId = $SessionId; ProcessName = $ProcessName; StartTime = $StartUtc
                Disposed = $false; MainWindowTitle = ''; MainModule = [pscustomobject]@{ FileName = 'C:\Example\client.exe' }
            }
            $process | Add-Member -MemberType ScriptMethod -Name Dispose -Value { $this.Disposed = $true }
            return $process
        }
    }

    BeforeEach {
        $script:launchClock = 0.0
        $script:launchTime = [datetimeoffset]'2026-12-27T16:00:00Z'
        $script:launchUri = 'ms-cloudpc:connect?authorigin=https%3A%2F%2Fexample.invalid&resource=example'
        $script:scopeId = 42
        $script:launchCount = 0
        $script:launchFlags = [System.Collections.Generic.List[uint32]]::new()
        $script:launchNative = [uint32]2147483648
        $script:launchFakeHandle = [Microsoft.Win32.SafeHandles.SafeWaitHandle]::new([IntPtr]1, $false)
        $script:launchSecondHandle = [Microsoft.Win32.SafeHandles.SafeWaitHandle]::new([IntPtr]2, $false)
        $baseId = $PID + 200
        $script:oldClient = Get-LaunchTestProcess -ProcessId $baseId -SessionId $script:scopeId -ProcessName 'msrdc' -StartUtc ($script:launchTime.UtcDateTime.AddMinutes(-3))
        $script:newClient = Get-LaunchTestProcess -ProcessId ($baseId + 1) -SessionId $script:scopeId -ProcessName 'MSRDC' -StartUtc ($script:launchTime.UtcDateTime.AddMilliseconds(500))
        $script:secondClient = Get-LaunchTestProcess -ProcessId ($baseId + 2) -SessionId $script:scopeId -ProcessName 'msrdc' -StartUtc ($script:launchTime.UtcDateTime.AddMilliseconds(750))
        $script:launchProcesses = @($script:newClient)
        $script:launchExitChecks = 0

        Mock -ModuleName PSAwake Initialize-AwakeInterop {}
        Mock -ModuleName PSAwake Invoke-Win32SetExecutionState {
            $script:launchFlags.Add($RawFlags)
            $prior = $script:launchNative
            $script:launchNative = $RawFlags
            return $prior
        }
        Mock -ModuleName PSAwake Get-AwakeLaunchSessionId { return $script:scopeId }
        Mock -ModuleName PSAwake Get-AwakeNow { return $script:launchTime }
        Mock -ModuleName PSAwake Get-AwakeMonotonicTime { return $script:launchClock }
        Mock -ModuleName PSAwake Start-Sleep { $script:launchClock += $Milliseconds / 1000.0 }
        Mock -ModuleName PSAwake Invoke-AwakeShellLaunch { $script:launchCount++ }
        Mock -ModuleName PSAwake Test-AwakeLaunchPickerHost { return $false }
        Mock -ModuleName PSAwake Get-AwakeLocalProcessList {
            $script:oldClient
            if ($script:launchCount -gt 0 -and $script:launchClock -ge 0.5) { $script:launchProcesses }
        }
        Mock -ModuleName PSAwake Get-AwakeLocalProcess {
            @($script:oldClient, $script:newClient, $script:secondClient) | Where-Object { $_.Id -eq $ProcessId }
        }
        Mock -ModuleName PSAwake Open-AwakeProcessHandle { return $script:launchFakeHandle }
        Mock -ModuleName PSAwake Test-AwakeProcessExited {
            $script:launchExitChecks++
            return ($script:launchExitChecks -gt 2)
        }
        Mock -ModuleName PSAwake Show-AwakeLaunchPicker { throw 'Unexpected picker' }
        Mock -ModuleName PSAwake Register-AwakeRequest {}
        Mock -ModuleName PSAwake Enter-AwakeLaunchGate {}
        Mock -ModuleName PSAwake Exit-AwakeLaunchGate {}
    }

    AfterEach {
        $script:launchFakeHandle.Dispose()
        $script:launchSecondHandle.Dispose()
    }

    It 'LCH-01 Validates regex and launch arguments before any wake or shell activity' {
        { Invoke-WithAwake -LaunchTarget $script:launchUri -ProcessNameRegex '[' } | Should -Throw -ErrorId 'AwakeInvalidProcessNameRegex*'
        { Invoke-WithAwake -LaunchTarget $script:launchUri -LaunchArguments '/S' } | Should -Throw -ErrorId 'AwakeInvalidLaunchArguments*'
        { Invoke-WithAwake -LaunchTarget 'file:///C:/example.lnk' } | Should -Throw -ErrorId 'AwakeInvalidLaunchTarget*'
        Should -Invoke -ModuleName PSAwake Initialize-AwakeInterop -Times 0 -Exactly
        Should -Invoke -ModuleName PSAwake Invoke-AwakeShellLaunch -Times 0 -Exactly
        Should -Invoke -ModuleName PSAwake Get-AwakeLocalProcessList -Times 0 -Exactly
    }

    It 'LCH-02 Previews literal shortcuts, a detached exe, and a protocol without side effects' {
        foreach ($leaf in 'Example [1].lnk', 'Example.url', 'Example.appref-ms', 'Example.exe') {
            $path = Join-Path -Path $TestDrive -ChildPath $leaf
            [System.IO.File]::WriteAllText($path, '')
            Invoke-WithAwake -LaunchTarget $path -WhatIf
        }
        Invoke-WithAwake -LaunchTarget $script:launchUri -ProcessNameRegex '^msrdc$' -PickerMode Always -WhatIf
        Should -Invoke -ModuleName PSAwake Initialize-AwakeInterop -Times 0 -Exactly
        Should -Invoke -ModuleName PSAwake Test-AwakeLaunchPickerHost -Times 0 -Exactly
        Should -Invoke -ModuleName PSAwake Invoke-AwakeShellLaunch -Times 0 -Exactly
    }

    It 'LCH-03 Finds only a delayed new matching process in the local session across 26 other sessions' {
        $script:foreignReads = [int[]]@(0)
        $foreign = @(foreach ($index in 1..26) {
                $process = Get-LaunchTestProcess -ProcessId ($script:newClient.Id + 30 + $index) -SessionId ($script:scopeId + $index) `
                    -ProcessName 'msrdc' -StartUtc $script:newClient.StartTime
                $reads = $script:foreignReads
                $process | Add-Member -Force -MemberType ScriptProperty -Name ProcessName -Value ({ $reads[0]++; return 'msrdc' }.GetNewClosure())
                $process
            })
        $noise = Get-LaunchTestProcess -ProcessId ($script:newClient.Id + 5) -SessionId $script:scopeId `
            -ProcessName 'OtherClient' -StartUtc $script:newClient.StartTime
        $script:launchProcesses = @($script:newClient, $noise) + $foreign
        Invoke-WithAwake -LaunchTarget $script:launchUri -ProcessNameRegex '^msrdc$' -StartupTimeoutSeconds 1 -Quiet
        $script:foreignReads[0] | Should -Be 0
        @($foreign | Where-Object { -not $_.Disposed }).Count | Should -Be 0
        $script:newClient.Disposed | Should -BeTrue
        Should -Invoke -ModuleName PSAwake Open-AwakeProcessHandle -Times 1 -Exactly
        Should -Invoke -ModuleName PSAwake Open-AwakeProcessHandle -Times 1 -Exactly -ParameterFilter { $ProcessId -eq $script:newClient.Id }
        Should -Invoke -ModuleName PSAwake Invoke-AwakeShellLaunch -Times 1 -Exactly -ParameterFilter { $Target -ceq $script:launchUri }
        Should -Invoke -ModuleName PSAwake Show-AwakeLaunchPicker -Times 0 -Exactly
        $script:launchFakeHandle.IsClosed | Should -BeTrue
        ($script:launchFlags -join ',') | Should -Be '2147483649,2147483648'
    }

    It 'LCH-04 Rejects PID reuse across handle acquisition and disposes without waiting' {
        Mock -ModuleName PSAwake Open-AwakeProcessHandle {
            $script:newClient.StartTime = $script:newClient.StartTime.AddTicks(1)
            return $script:launchFakeHandle
        }
        { Invoke-WithAwake -LaunchTarget $script:launchUri -ProcessNameRegex '^msrdc$' -StartupTimeoutSeconds 1 -Quiet } |
            Should -Throw -ErrorId 'AwakeLaunchUnresolved*'
        $script:launchFakeHandle.IsClosed | Should -BeTrue
        Should -Invoke -ModuleName PSAwake Test-AwakeProcessExited -Times 0 -Exactly
        ($script:launchFlags -join ',') | Should -Be '2147483649,2147483648'
    }

    It 'LCH-05 Skips a denied or exited process without aborting other candidates' {
        $denied = Get-LaunchTestProcess -ProcessId ($script:newClient.Id + 20) -SessionId $script:scopeId `
            -ProcessName 'msrdc' -StartUtc $script:newClient.StartTime
        $denied | Add-Member -Force -MemberType ScriptProperty -Name StartTime -Value { throw [System.UnauthorizedAccessException]::new() }
        $exited = Get-LaunchTestProcess -ProcessId ($script:newClient.Id + 21) -SessionId $script:scopeId `
            -ProcessName 'msrdc' -StartUtc $script:newClient.StartTime
        $exited | Add-Member -Force -MemberType ScriptProperty -Name StartTime -Value { throw [System.InvalidOperationException]::new() }
        $script:launchProcesses = @($denied, $exited, $script:newClient)
        Invoke-WithAwake -LaunchTarget $script:launchUri -ProcessNameRegex '^msrdc$' -StartupTimeoutSeconds 1 -Quiet
        $denied.Disposed | Should -BeTrue
        $exited.Disposed | Should -BeTrue
        Should -Invoke -ModuleName PSAwake Open-AwakeProcessHandle -Times 1 -Exactly
    }

    It 'LCH-06 Does not prompt or open a process when non-interactive and <Kind>' -ForEach @(
        @{ Kind = 'no new match'; Case = 'empty' }
        @{ Kind = 'ambiguous'; Case = 'many' }
        @{ Kind = 'no name hint'; Case = 'unfiltered' }
    ) {
        $options = @{ ProcessNameRegex = '^msrdc$' }
        if ($Case -eq 'empty') { $script:launchProcesses = @() }
        if ($Case -eq 'many') { $script:launchProcesses = @($script:newClient, $script:secondClient) }
        if ($Case -eq 'unfiltered') { $options.Clear() }
        { Invoke-WithAwake -LaunchTarget $script:launchUri @options -PickerMode Auto -StartupTimeoutSeconds 1 -Quiet } |
            Should -Throw -ErrorId 'AwakeLaunchUnresolved*'
        Should -Invoke -ModuleName PSAwake Show-AwakeLaunchPicker -Times 0 -Exactly
        Should -Invoke -ModuleName PSAwake Open-AwakeProcessHandle -Times 0 -Exactly
        ($script:launchFlags -join ',') | Should -Be '2147483649,2147483648'
    }

    It 'LCH-07 Passes only session-local candidates to the picker and cancels without opening a process' {
        $foreign = Get-LaunchTestProcess -ProcessId ($script:newClient.Id + 25) -SessionId ($script:scopeId + 1) `
            -ProcessName 'msrdc' -StartUtc $script:newClient.StartTime
        $script:launchProcesses = @($script:newClient, $script:secondClient, $foreign)
        Mock -ModuleName PSAwake Test-AwakeLaunchPickerHost { return $true }
        Mock -ModuleName PSAwake Show-AwakeLaunchPicker {
            $New.Count | Should -Be 2
            $Existing.Count | Should -Be 1
            @(@($New) + @($Existing) | Where-Object { $_.SessionId -ne $SessionId }).Count | Should -Be 0
            return [pscustomobject]@{ Action = 'Cancel'; Candidates = @() }
        }
        Invoke-WithAwake -LaunchTarget $script:launchUri -ProcessNameRegex '^msrdc$' -PickerMode Auto -StartupTimeoutSeconds 1 -Quiet
        Should -Invoke -ModuleName PSAwake Show-AwakeLaunchPicker -Times 1 -Exactly
        Should -Invoke -ModuleName PSAwake Open-AwakeProcessHandle -Times 0 -Exactly
        ($script:launchFlags -join ',') | Should -Be '2147483649,2147483648'
    }

    It 'LCH-08 Rescans without relaunching and can bind an existing process explicitly' {
        $script:launchProcesses = @()
        $script:launchPickerCalls = 0
        Mock -ModuleName PSAwake Test-AwakeLaunchPickerHost { return $true }
        Mock -ModuleName PSAwake Show-AwakeLaunchPicker {
            $New.Count | Should -Be 0
            $Existing.Count | Should -Be 1
            $script:launchPickerCalls++
            if ($script:launchPickerCalls -eq 1) { return [pscustomobject]@{ Action = 'Retry'; Candidates = @() } }
            return [pscustomobject]@{ Action = 'Track'; Candidates = $Existing }
        }
        Invoke-WithAwake -LaunchTarget $script:launchUri -ProcessNameRegex '^msrdc$' -PickerMode Auto -StartupTimeoutSeconds 1 -Quiet
        Should -Invoke -ModuleName PSAwake Invoke-AwakeShellLaunch -Times 1 -Exactly
        Should -Invoke -ModuleName PSAwake Open-AwakeProcessHandle -Times 1 -Exactly -ParameterFilter { $ProcessId -eq $script:oldClient.Id }
        $script:launchFakeHandle.IsClosed | Should -BeTrue
    }

    It 'LCH-15 Reuses the sole live baseline worker without a picker and reports its real name and PID' {
        $script:launchProcesses = @()
        $records = @(Invoke-WithAwake -Name 'Second desktop' -LaunchTarget $script:launchUri -ProcessNameRegex '^msrdc$' `
                -ReuseExistingProcess -StartupTimeoutSeconds 1 6>&1)
        $line = $records | Where-Object { $_ -is [System.Management.Automation.InformationRecord] -and $_.MessageData -like '*waiting on*' }
        $line.MessageData | Should -BeExactly "Awake [Second desktop]: waiting on msrdc.exe (PID $($script:oldClient.Id); existing process)."
        @($records | Where-Object { $_ -isnot [System.Management.Automation.InformationRecord] }) | Should -HaveCount 0
        Should -Invoke -ModuleName PSAwake Show-AwakeLaunchPicker -Times 0 -Exactly
        Should -Invoke -ModuleName PSAwake Invoke-AwakeShellLaunch -Times 1 -Exactly
        Should -Invoke -ModuleName PSAwake Open-AwakeProcessHandle -Times 1 -Exactly -ParameterFilter { $ProcessId -eq $script:oldClient.Id }
        $script:launchFakeHandle.IsClosed | Should -BeTrue
    }

    It 'LCH-16 Rechecks a vanished transient worker without launching the target again' {
        Mock -ModuleName PSAwake Get-AwakeLocalProcessList {
            $script:oldClient
            if ($script:launchCount -gt 0 -and $script:launchClock -ge 0.5 -and $script:launchClock -lt 1.25) {
                $script:newClient
            }
        }
        Invoke-WithAwake -LaunchTarget $script:launchUri -ProcessNameRegex '^msrdc$' -ReuseExistingProcess -StartupTimeoutSeconds 1 -Quiet
        Should -Invoke -ModuleName PSAwake Invoke-AwakeShellLaunch -Times 1 -Exactly
        Should -Invoke -ModuleName PSAwake Open-AwakeProcessHandle -Times 0 -Exactly -ParameterFilter { $ProcessId -eq $script:newClient.Id }
        Should -Invoke -ModuleName PSAwake Open-AwakeProcessHandle -Times 1 -Exactly -ParameterFilter { $ProcessId -eq $script:oldClient.Id }
    }

    It 'LCH-17 Refuses an ambiguous baseline and requires an explicit process-name filter for reuse' {
        Mock -ModuleName PSAwake Get-AwakeLocalProcessList { $script:oldClient; $script:secondClient }
        { Invoke-WithAwake -LaunchTarget $script:launchUri -ReuseExistingProcess -WhatIf } |
            Should -Throw -ErrorId 'AwakeReuseRequiresRegex*'
        { Invoke-WithAwake -LaunchTarget $script:launchUri -ProcessNameRegex '^msrdc$' -ReuseExistingProcess -StartupTimeoutSeconds 1 -Quiet } |
            Should -Throw -ErrorId 'AwakeLaunchUnresolved*'
        Should -Invoke -ModuleName PSAwake Open-AwakeProcessHandle -Times 0 -Exactly
    }

    It 'LCH-18 Releases the serialized launch gate before the steady-state wait' {
        $script:launchProcesses = @()
        $script:launchGateReleased = $false
        Mock -ModuleName PSAwake Exit-AwakeLaunchGate { $script:launchGateReleased = $true }
        Mock -ModuleName PSAwake Start-Sleep {
            $script:launchGateReleased | Should -BeTrue
            $script:launchClock += 1
        } -ParameterFilter { $Milliseconds -eq 1000 }
        Invoke-WithAwake -LaunchTarget $script:launchUri -ProcessNameRegex '^msrdc$' -ReuseExistingProcess -StartupTimeoutSeconds 1 -Quiet
    }

    It 'LCH-19 Hands a background launch to a worker without a console-side wake frame or launch' {
        Mock -ModuleName PSAwake Invoke-AwakeDetachedWorker {
            $Spec.Options.ReuseExistingProcess | Should -BeTrue
            $Spec.Options.ProcessNameRegex | Should -Be '^msrdc$'
            [pscustomobject]@{ Id = [guid]::NewGuid(); Mode = 'Background' }
        }
        { Invoke-WithAwake -LaunchTarget $script:launchUri -ProcessNameRegex '^msrdc$' -Background -PickerMode Always -WhatIf } |
            Should -Throw -ErrorId 'AwakeBackgroundRequiresNoPicker*'
        Invoke-WithAwake -LaunchTarget $script:launchUri -ProcessNameRegex '^msrdc$' -Background -WhatIf
        $request = Invoke-WithAwake -LaunchTarget $script:launchUri -ProcessNameRegex '^msrdc$' -ReuseExistingProcess -Background
        $request.Mode | Should -Be 'Background'
        Should -Invoke -ModuleName PSAwake Invoke-AwakeDetachedWorker -Times 1 -Exactly
        Should -Invoke -ModuleName PSAwake Invoke-AwakeShellLaunch -Times 0 -Exactly
        Should -Invoke -ModuleName PSAwake Invoke-Win32SetExecutionState -Times 0 -Exactly
    }

    It 'LCH-09 Keeps the outer wake frame and holds multiple selected processes until the last exit' {
        $script:launchProcesses = @($script:newClient, $script:secondClient)
        Mock -ModuleName PSAwake Test-AwakeLaunchPickerHost { return $true }
        Mock -ModuleName PSAwake Show-AwakeLaunchPicker { return [pscustomobject]@{ Action = 'Track'; Candidates = $New } }
        Mock -ModuleName PSAwake Open-AwakeProcessHandle { return $script:launchSecondHandle } -ParameterFilter { $ProcessId -eq $script:secondClient.Id }
        Mock -ModuleName PSAwake Test-AwakeProcessExited {
            if ($script:launchClock -lt 2) { return $false }
            if ($Handle -eq $script:launchSecondHandle) { return $true }
            return ($script:launchClock -ge 3)
        }
        Invoke-WithAwake -DisplayOn -Quiet -ArgumentList $script:launchUri -ScriptBlock {
            param($target)
            Invoke-WithAwake -LaunchTarget $target -PickerMode Always -StartupTimeoutSeconds 1 -Quiet
        }
        $script:launchClock | Should -Be 3
        $script:launchFakeHandle.IsClosed | Should -BeTrue
        $script:launchSecondHandle.IsClosed | Should -BeTrue
        ($script:launchFlags -join ',') | Should -Be '2147483651,2147483651,2147483651,2147483648'
    }

    It 'LCH-10 Restores after an interrupted discovery or steady-state sleep' -ForEach @(
        @{ Phase = 'discovery'; Delay = 750; ShouldClose = $false }
        @{ Phase = 'waiting'; Delay = 1000; ShouldClose = $true }
    ) {
        $script:launchInterruptDelay = $Delay
        Mock -ModuleName PSAwake Start-Sleep { throw 'Simulated interruption' } -ParameterFilter { $Milliseconds -eq $script:launchInterruptDelay }
        { Invoke-WithAwake -LaunchTarget $script:launchUri -ProcessNameRegex '^msrdc$' -StartupTimeoutSeconds 1 -Quiet } |
            Should -Throw '*Simulated interruption*'
        $script:launchFakeHandle.IsClosed | Should -Be $ShouldClose
        ($script:launchFlags -join ',') | Should -Be '2147483649,2147483648'
    }

    It 'LCH-11 Enforces a regex match budget and restores after a discovery error' {
        $script:newClient.ProcessName = ('a' * 5000) + '!'
        { Invoke-WithAwake -LaunchTarget $script:launchUri -ProcessNameRegex '^(a+)+$' -StartupTimeoutSeconds 1 -Quiet } |
            Should -Throw -ErrorId 'AwakeProcessNameRegexTimeout*'
        Should -Invoke -ModuleName PSAwake Open-AwakeProcessHandle -Times 0 -Exactly
        ($script:launchFlags -join ',') | Should -Be '2147483649,2147483648'
    }

    It 'LCH-12 Rejects an unavailable Always picker before shell activation' {
        { Invoke-WithAwake -LaunchTarget $script:launchUri -PickerMode Always -Quiet } |
            Should -Throw -ErrorId 'AwakeLaunchPickerUnavailable*'
        Should -Invoke -ModuleName PSAwake Invoke-AwakeShellLaunch -Times 0 -Exactly
        ($script:launchFlags -join ',') | Should -Be '2147483649,2147483648'
    }

    It 'LCH-13 Restores on shell failure without starting a discovery wait' {
        Mock -ModuleName PSAwake Invoke-AwakeShellLaunch { throw 'Simulated shell failure' }
        { Invoke-WithAwake -LaunchTarget $script:launchUri -StartupTimeoutSeconds 1 -Quiet } |
            Should -Throw '*Simulated shell failure*'
        Should -Invoke -ModuleName PSAwake Start-Sleep -Times 0 -Exactly
        Should -Invoke -ModuleName PSAwake Open-AwakeProcessHandle -Times 0 -Exactly
        ($script:launchFlags -join ',') | Should -Be '2147483649,2147483648'
    }

    It 'LCH-14 Enriches only verified picker rows when path metadata is <PathState>' -ForEach @(
        @{ PathState = 'denied'; ExpectedPath = '' }
        @{ PathState = 'null'; ExpectedPath = '' }
        @{ PathState = 'missing'; ExpectedPath = '' }
        @{ PathState = 'incomplete'; ExpectedPath = '' }
        @{ PathState = 'readable'; ExpectedPath = 'C:\Example\client.exe' }
    ) {
        $script:newClient.MainWindowTitle = 'Client' + [char]27 + ' Title'
        switch ($PathState) {
            'denied' {
                $script:newClient | Add-Member -Force -MemberType ScriptProperty -Name MainModule -Value { throw [System.UnauthorizedAccessException]::new() }
            }
            'null' { $script:newClient.MainModule = $null }
            'missing' { $script:newClient.PSObject.Properties.Remove('MainModule') }
            'incomplete' { $script:newClient.MainModule = [pscustomobject]@{ ModuleName = 'client.exe' } }
        }
        $candidate = [pscustomobject]@{ Id = $script:newClient.Id; SessionId = $script:scopeId; StartUtc = $script:newClient.StartTime }
        $foreign = [pscustomobject]@{ Id = $script:secondClient.Id; SessionId = $script:scopeId + 1; StartUtc = $script:secondClient.StartTime }
        $rows = @(& (Get-Module -Name PSAwake) {
                param($Local, $Other, $LocalSession)
                Get-AwakeLaunchPickerRow -Candidate $Other -SessionId $LocalSession
                Get-AwakeLaunchPickerRow -Candidate $Local -SessionId $LocalSession
            } $candidate $foreign $script:scopeId)
        $rows.Count | Should -Be 1
        $rows[0].Id | Should -Be $candidate.Id
        $rows[0].MainWindowTitle | Should -BeExactly 'Client  Title'
        $rows[0].Path | Should -BeExactly $ExpectedPath
        $rows[0].PSObject.Properties.Name | Should -Not -Contain 'CommandLine'
        Should -Invoke -ModuleName PSAwake Get-AwakeLocalProcess -Times 0 -Exactly -ParameterFilter { $ProcessId -eq $script:secondClient.Id }
    }
}
