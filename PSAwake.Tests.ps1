#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }

BeforeAll {
    $script:manifestPath = Join-Path $PSScriptRoot 'PSAwake.psd1'
    $script:formatPath = Join-Path $PSScriptRoot 'PSAwake.Format.ps1xml'
    $script:typesPath = Join-Path $PSScriptRoot 'PSAwake.Types.ps1xml'
    Import-Module $script:manifestPath -Force
}

Describe '1. -WhatIf Safety & Secret Redaction' {
    It 'Does not load Win32 interop or alter power state under -WhatIf' {
        Mock -ModuleName PSAwake Initialize-AwakeInterop {}
        Mock -ModuleName PSAwake Invoke-Win32SetExecutionState { return [uint32]2147483648 }

        Start-Awake -Minutes 30 -DisplayOn -WhatIf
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

Describe '2. Timed Operation & Single Win32 Acquisition' {
    BeforeEach {
        Mock -ModuleName PSAwake Initialize-AwakeInterop {}
        Mock -ModuleName PSAwake Start-Sleep {}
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

    It 'Restores prior state and preserves the workload exception' {
        $script:calls = [System.Collections.Generic.List[uint32]]::new()
        Mock -ModuleName PSAwake Invoke-Win32SetExecutionState {
            $script:calls.Add($RawFlags)
            return [uint32]2147483648
        }

        { Invoke-WithAwake -Quiet -ScriptBlock { throw 'Workload Boom' } } | Should -Throw '*Workload Boom*'

        $script:calls[-1] | Should -Be ([uint32]2147483648)
        (Get-AwakeStatus).IsSessionActive | Should -BeFalse
    }

    It 'Does not mask the workload exception even if Exit-AwakeState fails under ErrorActionPreference=Stop' {
        $script:callCount = 0
        Mock -ModuleName PSAwake Invoke-Win32SetExecutionState {
            $script:callCount++
            if ($script:callCount -eq 1) { return [uint32]2147483648 }
            return [uint32]0
        }

        $oldEap = $ErrorActionPreference
        $ErrorActionPreference = 'Stop'
        try {
            { Invoke-WithAwake -Quiet -ScriptBlock { throw 'Primary Workload Failure' } 2>$null } |
                Should -Throw '*Primary Workload Failure*'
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
            $refNow = [datetime]'2026-12-13 18:00:00'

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

    It 'Preserves native executable $LASTEXITCODE without writing automatic variables' -Skip:($env:OS -ne 'Windows_NT') {
        Invoke-WithAwake -Quiet -ScriptBlock { & cmd.exe /c "exit 42" }
        $LASTEXITCODE | Should -Be 42
    }
}

Describe '10. Module Manifest & Format.ps1xml Validation' {
    Context 'PSAwake.psd1 Manifest' {
        It 'Passes Test-ModuleManifest with expected metadata and zero wildcard exports' {
            $manifest = Test-ModuleManifest -Path $script:manifestPath -ErrorAction Stop

            $manifest.Name                     | Should -Be 'PSAwake'
            $manifest.Version                  | Should -Be ([version]'2.0.0')
            $manifest.RootModule               | Should -Be 'PSAwake.psm1'
            $manifest.ExportedFunctions.Keys   | Should -HaveCount 3
            $manifest.ExportedAliases.Keys     | Should -HaveCount 4

            # Verify rawpsd1 contains no '*' wildcards that degrade PowerShell auto-discovery
            $rawData = Import-PowerShellDataFile -LiteralPath $script:manifestPath
            $rawData.FunctionsToExport | Should -Not -Contain '*'
            $rawData.AliasesToExport   | Should -Not -Contain '*'
            $rawData.CmdletsToExport   | Should -BeNullOrEmpty
            $rawData.VariablesToExport | Should -BeNullOrEmpty
            $rawData.FormatsToProcess  | Should -Contain 'PSAwake.Format.ps1xml'
        }
    }

    Context 'PSAwake.Format.ps1xml Schema & Registration' {
        It 'Parses as well-formed XML and registers Table and List views for PSAwake.Status' {
            { [xml](Get-Content -LiteralPath $script:formatPath -Raw -ErrorAction Stop) } | Should -Not -Throw

            $formatData = Get-FormatData -TypeName 'PSAwake.Status'
            $formatData | Should -Not -BeNullOrEmpty

            $controlTypes = $formatData.FormatViewDefinition.Control | ForEach-Object { $_.GetType().Name }
            $controlTypes | Should -Contain 'TableControl'
            $controlTypes | Should -Contain 'ListControl'
        }

        It 'Renders compact Table headers and "-" placeholders when session is inactive' {
            Mock -ModuleName PSAwake Initialize-AwakeInterop {}
            Mock -ModuleName PSAwake Invoke-Win32GetSystemExecutionState { return [uint32]0 }

            $rendered = Get-AwakeStatus | Out-String -Width 140

            $rendered | Should -Match 'Active\s+SessionMode\s+Depth\s+Remaining\s+OSSystem\s+OSDisplay\s+Operation'
            $rendered | Should -Match 'False\s+Inactive\s+0\s+-\s+False\s+False\s+-'
        }

        It 'Renders "Indefinite" in Remaining column when active without a target end time' {
            $indefiniteObj = [PSCustomObject]@{
                PSTypeName        = 'PSAwake.Status'
                ProcessId         = $PID
                IsSessionActive   = $true
                NestingDepth      = 1
                SessionMode       = 'System + Display'
                SourceCommand     = 'Start-Awake'
                OperationName     = 'Interactive Timer'
                StartedAt         = Get-Date
                TargetEndTime     = $null
                Remaining         = $null
                OSSystemRequired  = $true
                OSDisplayRequired = $true
                OSAwayMode        = $false
            }

            $rendered = $indefiniteObj | Out-String -Width 140
            $rendered | Should -Match 'True\s+System \+ Display\s+1\s+Indefinite\s+True\s+True\s+Interactive Timer'
        }

        It 'Renders multi-day Remaining durations (e.g., 26h -> 1d 02:00:00) without 24h wrap' {
            $multiDayObj = [PSCustomObject]@{
                PSTypeName        = 'PSAwake.Status'
                ProcessId         = $PID
                IsSessionActive   = $true
                NestingDepth      = 1
                SessionMode       = 'SystemOnly'
                SourceCommand     = 'Start-Awake'
                OperationName     = 'Long Migration'
                StartedAt         = Get-Date
                TargetEndTime     = (Get-Date).AddHours(26)
                Remaining         = [timespan]::FromHours(26)
                OSSystemRequired  = $true
                OSDisplayRequired = $false
                OSAwayMode        = $false
            }

            $rendered = $multiDayObj | Out-String -Width 140
            $rendered | Should -Match '1d 02:00:00'
            $rendered | Should -Match 'Long Migration'
        }

        It 'Renders all 12 properties cleanly under Format-List' {
            Mock -ModuleName PSAwake Initialize-AwakeInterop {}
            Mock -ModuleName PSAwake Invoke-Win32GetSystemExecutionState { return [uint32]1 }

            $listOutput = Get-AwakeStatus | Format-List | Out-String -Width 140

            foreach ($label in @('ProcessId', 'IsSessionActive', 'NestingDepth', 'SessionMode', 'OSSystemRequired', 'OSAwayMode')) {
                $listOutput | Should -Match "$label\s*:"
            }
        }
    }

    It 'Declares explicit [OutputType()] metadata on all exported functions' {
        (Get-Command Start-Awake).OutputType.Type      | Should -Contain ([void])
        (Get-Command Invoke-WithAwake).OutputType.Type | Should -Contain ([psobject])

        $statusCmd = Get-Command Get-AwakeStatus
        $statusCmd.OutputType.Name | Should -Contain 'PSAwake.Status'
        $statusCmd.OutputType.Type | Should -Contain ([bool])
    }

    Context 'PSAwake.Types.ps1xml ETS Computed Members' {
        It 'Parses as valid XML and registers PSAwake.Status TypeData via manifest' {
            { [xml](Get-Content -LiteralPath $script:typesPath -Raw -ErrorAction Stop) } | Should -Not -Throw

            $rawData = Import-PowerShellDataFile -LiteralPath $script:manifestPath
            $rawData.TypesToProcess | Should -Contain 'PSAwake.Types.ps1xml'

            $typeData = Get-TypeData -TypeName 'PSAwake.Status'
            $typeData | Should -Not -BeNullOrEmpty
            $typeData.Members.Keys | Should -Contain 'IsAnyAwake'
            $typeData.Members.Keys | Should -Contain 'IsIndefinite'
            $typeData.Members.Keys | Should -Contain 'Elapsed'
            $typeData.Members.Keys | Should -Contain 'RemainingFormatted'
            $typeData.Members.Keys | Should -Contain 'PromptBadge'

            $sampleInstance = [PSCustomObject]@{ PSTypeName = 'PSAwake.Status' }
            $sampleInstance.PSObject.Members['Summary'].MemberType | Should -Be 'PropertySet'
        }


        It 'Evaluates ScriptProperties and AliasProperties accurately for active and OS-only states' {
            $activeIndefinite = [PSCustomObject]@{
                PSTypeName        = 'PSAwake.Status'
                ProcessId         = $PID
                IsSessionActive   = $true
                NestingDepth      = 2
                SessionMode       = 'System + Display'
                SourceCommand     = 'Invoke-WithAwake'
                OperationName     = 'Build'
                StartedAt         = (Get-Date).AddSeconds(-15)
                TargetEndTime     = $null
                Remaining         = $null
                OSSystemRequired  = $true
                OSDisplayRequired = $true
                OSAwayMode        = $false
            }

            $activeIndefinite.Active               | Should -BeTrue
            $activeIndefinite.Depth                | Should -Be 2
            $activeIndefinite.Mode                 | Should -Be 'System + Display'
            $activeIndefinite.IsAnyAwake           | Should -BeTrue
            $activeIndefinite.IsIndefinite         | Should -BeTrue
            $activeIndefinite.RemainingFormatted   | Should -Be 'Indefinite'
            $activeIndefinite.PromptBadge          | Should -Be '[AWAKE+DISP]'
            $activeIndefinite.Elapsed.TotalSeconds | Should -BeGreaterOrEqual 14

            $osOnly = [PSCustomObject]@{
                PSTypeName        = 'PSAwake.Status'
                ProcessId         = $PID
                IsSessionActive   = $false
                NestingDepth      = 0
                SessionMode       = 'Inactive'
                SourceCommand     = $null
                OperationName     = $null
                StartedAt         = $null
                TargetEndTime     = $null
                Remaining         = $null
                OSSystemRequired  = $true
                OSDisplayRequired = $false
                OSAwayMode        = $false
            }

            $osOnly.IsAnyAwake         | Should -BeTrue
            $osOnly.IsIndefinite       | Should -BeFalse
            $osOnly.Elapsed            | Should -BeNullOrEmpty
            $osOnly.RemainingFormatted | Should -Be '-'
            $osOnly.PromptBadge        | Should -Be '[OS:AWAKE]'
        }

        It 'Expands the Summary PropertySet via Select-Object' {
            Mock -ModuleName PSAwake Initialize-AwakeInterop {}
            Mock -ModuleName PSAwake Invoke-Win32GetSystemExecutionState { return [uint32]0 }

            $projected = Get-AwakeStatus | Select-Object -Property Summary
            $projected.PSObject.Properties.Name | Should -Contain 'RemainingFormatted'
            $projected.PSObject.Properties.Name | Should -Not -Contain 'ProcessId'
        }
    }


}

Describe '11. Build-PSAwakeInstaller End-to-End Integration' {
    BeforeAll {
        $script:buildScriptPath = Join-Path $PSScriptRoot 'Build-PSAwakeInstaller.ps1'
        $script:sandboxRoot = Join-Path $TestDrive 'EndToEnd'
        $script:distInstaller = Join-Path $script:sandboxRoot 'dist\Install-PSAwake.ps1'
        $script:fakeDocuments = Join-Path $script:sandboxRoot 'FakeDocuments'

        # Compile inside Describe-level BeforeAll so $TestDrive retains it across child Contexts
        $script:builtArtifact = & $script:buildScriptPath `
            -SourcePath $PSScriptRoot `
            -OutputPath $script:distInstaller `
            -InformationAction SilentlyContinue
    }

    AfterAll {
        if (Test-Path -LiteralPath $script:manifestPath) {
            Remove-Module -Name PSAwake -Force -ErrorAction SilentlyContinue
            if (Get-TypeData -TypeName 'PSAwake.Status') {
                Remove-TypeData -TypeName 'PSAwake.Status' -ErrorAction SilentlyContinue
            }
            Import-Module -Name $script:manifestPath -Force
        }
    }

    Context 'Build Compilation & Static Verification' {
        It 'Compiles Install-PSAwake.ps1 with UTF-8 BOM, valid AST, and matching ModuleVersion' {
            $expectedVersion = (Import-PowerShellDataFile -LiteralPath $script:manifestPath).ModuleVersion

            $script:builtArtifact          | Should -Not -BeNullOrEmpty
            $script:builtArtifact.FullName | Should -Be $script:distInstaller
            Test-Path -LiteralPath $script:distInstaller | Should -BeTrue

            $rawBytes = [System.IO.File]::ReadAllBytes($script:distInstaller)
            $rawBytes[0] | Should -Be 0xEF
            $rawBytes[1] | Should -Be 0xBB
            $rawBytes[2] | Should -Be 0xBF

            $tokens = $null
            $errors = $null
            $null = [System.Management.Automation.Language.Parser]::ParseFile(
                $script:distInstaller, [ref]$tokens, [ref]$errors
            )
            $errors.Count | Should -Be 0

            $installerText = [System.IO.File]::ReadAllText($script:distInstaller)
            $installerText | Should -Match ([regex]::Escape("`$moduleVersion = '$expectedVersion'"))
        }


        It 'Fails fast when a required source file is missing or malformed' {
            $brokenSrc = Join-Path $TestDrive 'BrokenSource'
            New-Item -Path $brokenSrc -ItemType Directory -Force | Out-Null
            Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'PSAwake.psd1') -Destination $brokenSrc

            # Missing PSAwake.psm1 and XML files must throw
            { & $script:buildScriptPath -SourcePath $brokenSrc -OutputPath (Join-Path $brokenSrc 'out.ps1') } |
                Should -Throw '*Required source file missing*'
        }
    }

    Context 'Sandboxed Offline Install, Idempotent Profile, and Uninstall' -Skip:($env:OS -ne 'Windows_NT') {
        It 'Respects -WhatIf without creating sandbox module directories or profiles' {
            $whatIfDocs = Join-Path $script:sandboxRoot 'WhatIfDocs'

            & $script:distInstaller -DocumentsRoot $whatIfDocs -Edition All -AddPromptBadge -WhatIf

            Test-Path -LiteralPath $whatIfDocs | Should -BeFalse
        }

        It 'Installs Desktop & Core editions, verifies SHA-256 + BOM, and preserves existing $PROFILE lines' {
            # Seed a pre-existing PowerShell 7 profile to verify non-destructive append
            $coreProfileDir = Join-Path $script:fakeDocuments 'PowerShell'
            $coreProfilePath = Join-Path $coreProfileDir 'Microsoft.PowerShell_profile.ps1'
            New-Item -Path $coreProfileDir -ItemType Directory -Force | Out-Null
            Set-Content -LiteralPath $coreProfilePath -Value '$env:CUSTOM_USER_SETTING = "KeepMe"' -Encoding UTF8

            $status = & $script:distInstaller -DocumentsRoot $script:fakeDocuments -Edition All -AddPromptBadge -InformationAction SilentlyContinue

            # Final installer output should be a live PSAwake.Status object
            $status.PSTypeNames | Should -Contain 'PSAwake.Status'

            $ver = (Import-PowerShellDataFile -LiteralPath $script:manifestPath).ModuleVersion
            $desktopVerDir = Join-Path $script:fakeDocuments "WindowsPowerShell\Modules\PSAwake\$ver"
            $coreVerDir = Join-Path $script:fakeDocuments "PowerShell\Modules\PSAwake\$ver"

            foreach ($dir in @($desktopVerDir, $coreVerDir)) {
                Test-Path -LiteralPath $dir | Should -BeTrue
                $m = Test-ModuleManifest -Path (Join-Path $dir 'PSAwake.psd1') -ErrorAction Stop
                $m.Version.ToString() | Should -Be $ver

                foreach ($f in @('PSAwake.psd1', 'PSAwake.psm1', 'PSAwake.Types.ps1xml', 'PSAwake.Format.ps1xml')) {
                    $b = [System.IO.File]::ReadAllBytes((Join-Path $dir $f))
                    $b[0..2] | Should -Be @(0xEF, 0xBB, 0xBF)
                }
            }

            # Re-run installer a second time to verify idempotent $PROFILE marker replacement (no duplication)
            $null = & $script:distInstaller -DocumentsRoot $script:fakeDocuments -Edition All -AddPromptBadge -InformationAction SilentlyContinue

            $profileText = Get-Content -LiteralPath $coreProfilePath -Raw
            $profileText | Should -Match 'CUSTOM_USER_SETTING = "KeepMe"'
            ([regex]::Matches($profileText, '# >>> PSAwake Prompt Indicator >>>')).Count | Should -Be 1
        }

        It 'Uninstalls both module trees and cleanly removes only the managed $PROFILE block' {
            & $script:distInstaller -DocumentsRoot $script:fakeDocuments -Edition All -Uninstall -InformationAction SilentlyContinue

            Test-Path -LiteralPath (Join-Path $script:fakeDocuments 'WindowsPowerShell\Modules\PSAwake') | Should -BeFalse
            Test-Path -LiteralPath (Join-Path $script:fakeDocuments 'PowerShell\Modules\PSAwake')        | Should -BeFalse

            $coreProfilePath = Join-Path $script:fakeDocuments 'PowerShell\Microsoft.PowerShell_profile.ps1'
            $cleanedProfile = Get-Content -LiteralPath $coreProfilePath -Raw
            $cleanedProfile | Should -Match 'CUSTOM_USER_SETTING = "KeepMe"'
            $cleanedProfile | Should -Not -Match 'PSAwake Prompt Indicator'
        }
    }
}
