#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }

BeforeAll {
    $script:repoRoot = Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent
    $script:manifestPath = Join-Path $script:repoRoot 'PSAwake.psd1'
    $script:formatPath = Join-Path $script:repoRoot 'PSAwake.Format.ps1xml'
    $script:typesPath = Join-Path $script:repoRoot 'PSAwake.Types.ps1xml'

    function Read-ManifestHashtable {
        [CmdletBinding()]
        [OutputType([hashtable])]
        param (
            [Parameter(Mandatory = $true)]
            [string]$Path
        )
        $tokens = $null
        $errors = $null
        $ast = [System.Management.Automation.Language.Parser]::ParseFile($Path, [ref]$tokens, [ref]$errors)
        $null = $tokens
        $null = $errors
        $htAst = $ast.Find({ param($node) $node -is [System.Management.Automation.Language.HashtableAst] }, $false)
        return $htAst.SafeGetValue()
    }

    Remove-Module -Name PSAwake -Force -ErrorAction SilentlyContinue
    if (Get-TypeData -TypeName 'PSAwake.Status') {
        Remove-TypeData -TypeName 'PSAwake.Status' -ErrorAction SilentlyContinue
    }
    Import-Module $script:manifestPath -Force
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
            $manifest.RootModule               | Should -Be 'PSAwake.psm1'
            $manifest.ExportedFunctions.Keys   | Should -HaveCount 4
            $manifest.ExportedAliases.Keys     | Should -HaveCount 4

            # Verify rawpsd1 contains no '*' wildcards that degrade PowerShell auto-discovery
            $rawData = Read-ManifestHashtable -Path $script:manifestPath
            $rawData.ModuleVersion | Should -Match '^\d+\.\d+\.\d+$'
            $manifest.Version | Should -Be ([version]$rawData.ModuleVersion)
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

            $rawData = Read-ManifestHashtable -Path $script:manifestPath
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
        $script:buildScriptPath = Join-Path $script:repoRoot 'Build-PSAwakeInstaller.ps1'
        $script:sandboxRoot = Join-Path $TestDrive 'EndToEnd'
        $script:distInstaller = Join-Path $script:sandboxRoot 'dist\Install-PSAwake.ps1'
        $script:fakeDocuments = Join-Path $script:sandboxRoot 'FakeDocuments'

        # Compile inside Describe-level BeforeAll so $TestDrive retains it across child Contexts
        $script:builtArtifact = & $script:buildScriptPath `
            -SourcePath $script:repoRoot `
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
        It 'Compiles Install-PSAwake.ps1 as UTF-8 without BOM, valid AST, and matching ModuleVersion' {
            $expectedVersion = (Read-ManifestHashtable -Path $script:manifestPath).ModuleVersion

            $script:builtArtifact          | Should -Not -BeNullOrEmpty
            $script:builtArtifact.FullName | Should -Be $script:distInstaller
            Test-Path -LiteralPath $script:distInstaller | Should -BeTrue

            $rawBytes = [System.IO.File]::ReadAllBytes($script:distInstaller)
            $hasBom = ($rawBytes.Length -ge 3 -and $rawBytes[0] -eq 0xEF -and $rawBytes[1] -eq 0xBB -and $rawBytes[2] -eq 0xBF)
            $hasBom | Should -BeFalse

            $tokens = $null
            $errors = $null
            $null = [System.Management.Automation.Language.Parser]::ParseFile(
                $script:distInstaller, [ref]$tokens, [ref]$errors
            )
            $errors.Count | Should -Be 0

            $installerText = [System.IO.File]::ReadAllText($script:distInstaller)
            $installerText | Should -Match ([regex]::Escape("`$moduleVersion = '$expectedVersion'"))
        }


        It 'Writes a relative output path under the PowerShell filesystem location' {
            Push-Location -LiteralPath $script:sandboxRoot
            try {
                $artifact = & $script:buildScriptPath -OutputPath '.\relative-build\Install-PSAwake.ps1'
                $expected = [System.IO.Path]::Combine($script:sandboxRoot, 'relative-build', 'Install-PSAwake.ps1')
                $artifact.FullName | Should -BeExactly $expected
                Test-Path -LiteralPath $expected -PathType Leaf | Should -BeTrue
            }
            finally {
                Pop-Location
            }
        }

        It 'Fails fast when a required source file is missing or malformed' {
            $brokenSrc = Join-Path $TestDrive 'BrokenSource'
            New-Item -Path $brokenSrc -ItemType Directory -Force | Out-Null
            Copy-Item -LiteralPath (Join-Path $script:repoRoot 'PSAwake.psd1') -Destination $brokenSrc

            # Missing PSAwake.psm1 and XML files must throw
            { & $script:buildScriptPath -SourcePath $brokenSrc -OutputPath (Join-Path $brokenSrc 'out.ps1') } |
                Should -Throw '*Required source file missing*'
        }

        It 'Throws when module script contains invalid PowerShell syntax' {
            $badSyntaxSrc = Join-Path $TestDrive 'BadSyntaxSource'
            New-Item -Path (Join-Path $badSyntaxSrc 'en-US') -ItemType Directory -Force | Out-Null

            foreach ($reqFile in @('PSAwake.psd1', 'PSAwake.Types.ps1xml', 'PSAwake.Format.ps1xml', 'en-US\about_PSAwake.help.txt')) {
                Copy-Item -LiteralPath (Join-Path $script:repoRoot $reqFile) -Destination (Join-Path $badSyntaxSrc $reqFile) -Force
            }
            Set-Content -LiteralPath (Join-Path $badSyntaxSrc 'PSAwake.psm1') -Value 'function Broken-Syntax { if ($true) {'

            { & $script:buildScriptPath -SourcePath $badSyntaxSrc -OutputPath (Join-Path $badSyntaxSrc 'out.ps1') } |
                Should -Throw '*Syntax error(s) in PSAwake.psm1*'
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

            $ver = (Read-ManifestHashtable -Path $script:manifestPath).ModuleVersion
            $desktopVerDir = Join-Path $script:fakeDocuments "WindowsPowerShell\Modules\PSAwake\$ver"
            $coreVerDir = Join-Path $script:fakeDocuments "PowerShell\Modules\PSAwake\$ver"

            foreach ($dir in @($desktopVerDir, $coreVerDir)) {
                Test-Path -LiteralPath $dir | Should -BeTrue
                $m = Test-ModuleManifest -Path (Join-Path $dir 'PSAwake.psd1') -ErrorAction Stop
                $m.Version.ToString() | Should -Be $ver

                foreach ($f in @('PSAwake.psd1', 'PSAwake.psm1', 'PSAwake.Types.ps1xml', 'PSAwake.Format.ps1xml', 'en-US\about_PSAwake.help.txt')) {
                    $b = [System.IO.File]::ReadAllBytes((Join-Path $dir $f))
                    $b[0..2] | Should -Be @(0xEF, 0xBB, 0xBF)
                }
            }

            # Re-run installer a second time to verify idempotent $PROFILE marker replacement (no duplication)
            $null = & $script:distInstaller -DocumentsRoot $script:fakeDocuments -Edition All -AddPromptBadge -InformationAction SilentlyContinue

            $profileText = Get-Content -LiteralPath $coreProfilePath -Raw
            $profileText | Should -Match 'CUSTOM_USER_SETTING = "KeepMe"'
            $profileText | Should -Match '\$st -and \$st\.IsSessionActive -and \$st\.PromptBadge'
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

        It 'Runs cleanly via a dot-sourced local ScriptBlock without leaking internal variables or preferences' {
            $iexDocs = Join-Path $script:sandboxRoot 'IexDocs'
            $installerRaw = Get-Content -LiteralPath $script:distInstaller -Raw
            $prevEap = $ErrorActionPreference
            $ErrorActionPreference = 'Continue'
            try {
                Remove-Variable -Name files, targets, moduleVersion -Scope Local -ErrorAction SilentlyContinue
                $status = . ([scriptblock]::Create($installerRaw)) -DocumentsRoot $iexDocs -Edition All -InformationAction SilentlyContinue

                $status.PSTypeNames | Should -Contain 'PSAwake.Status'
                (Get-Variable -Name files -Scope Local -ErrorAction SilentlyContinue)         | Should -BeNullOrEmpty
                (Get-Variable -Name targets -Scope Local -ErrorAction SilentlyContinue)       | Should -BeNullOrEmpty
                (Get-Variable -Name moduleVersion -Scope Local -ErrorAction SilentlyContinue) | Should -BeNullOrEmpty
                $ErrorActionPreference | Should -Be 'Continue'
            }
            finally {
                $ErrorActionPreference = $prevEap
            }
        }

        It 'Installs module files without importing PSAwake or running Get-AwakeStatus when -NoImport is specified' {
            $noImportDocs = Join-Path $script:sandboxRoot 'NoImportDocs'
            $ver = (Read-ManifestHashtable -Path $script:manifestPath).ModuleVersion

            Remove-Module -Name PSAwake -Force -ErrorAction SilentlyContinue
            if (Get-TypeData -TypeName 'PSAwake.Status') {
                Remove-TypeData -TypeName 'PSAwake.Status' -ErrorAction SilentlyContinue
            }

            try {
                $result = & $script:distInstaller -DocumentsRoot $noImportDocs -Edition All -NoImport -InformationAction SilentlyContinue

                $result | Should -BeNullOrEmpty
                (Get-Module -Name PSAwake) | Should -BeNullOrEmpty

                $desktopVerDir = Join-Path $noImportDocs "WindowsPowerShell\Modules\PSAwake\$ver"
                $coreVerDir = Join-Path $noImportDocs "PowerShell\Modules\PSAwake\$ver"

                foreach ($dir in @($desktopVerDir, $coreVerDir)) {
                    Test-Path -LiteralPath $dir | Should -BeTrue
                    $m = Test-ModuleManifest -Path (Join-Path $dir 'PSAwake.psd1') -ErrorAction Stop
                    $m.Version.ToString() | Should -Be $ver
                }
            }
            finally {
                Import-Module -Name $script:manifestPath -Force
            }
        }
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

            Push-Location -LiteralPath $compDir
            try {
                $fpComp = TabExpansion2 -inputScript 'iawake -FilePath ' -cursorColumn 17
                $texts = $fpComp.CompletionMatches.CompletionText
                $texts | Should -Contain '.\run.ps1'
                $texts | Should -Contain "'.\my batch.cmd'"
                $texts | Should -Contain "'sub folder\'"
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

        It 'Rejects invalid calendar date and out-of-range clock strings with InvalidUntilFormat (<BadInput>)' -TestCases @(
            @{ BadInput = '2026-02-29 12:00' }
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

                    $ampmTarget = Resolve-AwakeUntil -Until '5:30 PM' -Now $refNow
                    $ampmTarget.Hour   | Should -Be 17
                    $ampmTarget.Minute | Should -Be 30
                }

                $script:cultureClock = [datetimeoffset]'2026-12-13T12:00:00+00:00'
                Mock -ModuleName PSAwake Initialize-AwakeInterop {}
                Mock -ModuleName PSAwake Invoke-Win32SetExecutionState { return [uint32]2147483648 }
                $script:elapsedSeconds = 0
                Mock -ModuleName PSAwake Get-AwakeNow { return $script:cultureClock }
                Mock -ModuleName PSAwake Get-AwakeMonotonicTime { return $script:elapsedSeconds }
                Mock -ModuleName PSAwake Start-Sleep { $script:elapsedSeconds += 5 }

                $cultureInfo = $null
                Start-Awake -Seconds 2 -NoProgress -InformationAction SilentlyContinue -InformationVariable cultureInfo
                $cultureInfo[0].MessageData | Should -Match '2026-12-13 12:00:02'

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

Describe '14. Agent Skills Export' {
    BeforeEach {
        $script:agentSandbox = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        New-Item -Path $script:agentSandbox -ItemType Directory -Force | Out-Null
    }

    It 'Generates AGENTS.md, CLAUDE.md, and .agents/skills/keep-alive/SKILL.md with UTF-8 no BOM and LF endings' {
        $infoMessages = $null
        $result = Export-AwakeAgentSkills -Path $script:agentSandbox -PassThru -InformationVariable infoMessages -InformationAction SilentlyContinue

        $result | Should -Not -BeNullOrEmpty
        $result.PSTypeNames | Should -Contain 'PSAwake.AgentSkillsExport'
        $result.Action | Should -Be 'Export'
        $result.TargetPath | Should -Be $script:agentSandbox
        $result.CreatedCount | Should -Be 3
        $result.OverwrittenCount | Should -Be 0
        $result.SkippedCount | Should -Be 0
        $infoMessages.Count | Should -Be 3

        foreach ($rel in @('AGENTS.md', 'CLAUDE.md', '.agents\skills\keep-alive\SKILL.md')) {
            $full = Join-Path $script:agentSandbox $rel
            Test-Path -LiteralPath $full -PathType Leaf | Should -BeTrue

            $bytes = [System.IO.File]::ReadAllBytes($full)
            $hasBom = ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF)
            $hasBom | Should -BeFalse

            $text = [System.IO.File]::ReadAllText($full)
            $text | Should -Not -Match "`r`n"
            $text | Should -Match "`n"
        }

        $tableOut = $result | Out-String -Width 140
        $tableOut | Should -Match 'Export\s+3\s+0\s+0\s+0'
    }

    It 'Skips existing files without -Force and overwrites them with -Force' {
        $agentsFile = Join-Path $script:agentSandbox 'AGENTS.md'
        Set-Content -LiteralPath $agentsFile -Value 'CUSTOM_SENTINEL' -NoNewline

        $skipResult = Export-AwakeAgentSkills -Path $script:agentSandbox -PassThru -InformationAction SilentlyContinue
        $skipResult.SkippedCount | Should -Be 1
        $skipResult.CreatedCount | Should -Be 2
        [System.IO.File]::ReadAllText($agentsFile) | Should -Be 'CUSTOM_SENTINEL'

        $forceResult = Export-AwakeAgentSkills -Path $script:agentSandbox -Force -PassThru -InformationAction SilentlyContinue
        $forceResult.OverwrittenCount | Should -Be 3
        [System.IO.File]::ReadAllText($agentsFile) | Should -Match 'PSAwake Agent Rules'

        $cleanResult = Export-AwakeAgentSkills -Path $script:agentSandbox -Clean -PassThru -InformationAction SilentlyContinue
        $cleanResult.RemovedCount | Should -Be 2
        Test-Path -LiteralPath $agentsFile -PathType Leaf | Should -BeTrue
    }

    It 'Respects -WhatIf without creating or removing files' {
        Export-AwakeAgentSkills -Path $script:agentSandbox -WhatIf
        Test-Path -LiteralPath (Join-Path $script:agentSandbox 'AGENTS.md') | Should -BeFalse
        Test-Path -LiteralPath (Join-Path $script:agentSandbox '.agents') | Should -BeFalse

        Export-AwakeAgentSkills -Path $script:agentSandbox -InformationAction SilentlyContinue
        Export-AwakeAgentSkills -Path $script:agentSandbox -Clean -WhatIf
        Test-Path -LiteralPath (Join-Path $script:agentSandbox 'AGENTS.md') | Should -BeTrue
        Test-Path -LiteralPath (Join-Path $script:agentSandbox '.agents') | Should -BeTrue
    }

    It 'Removes generated files but leaves directories in place when -Clean is specified' {
        Export-AwakeAgentSkills -Path $script:agentSandbox -InformationAction SilentlyContinue

        $cleanResult = Export-AwakeAgentSkills -Path $script:agentSandbox -Clean -PassThru -InformationAction SilentlyContinue
        $cleanResult.Action | Should -Be 'Clean'
        $cleanResult.RemovedCount | Should -Be 3

        Test-Path -LiteralPath (Join-Path $script:agentSandbox '.agents') -PathType Container | Should -BeTrue
        Test-Path -LiteralPath (Join-Path $script:agentSandbox '.agents\skills\keep-alive\SKILL.md') | Should -BeFalse
        Test-Path -LiteralPath (Join-Path $script:agentSandbox 'AGENTS.md') | Should -BeFalse
        Test-Path -LiteralPath (Join-Path $script:agentSandbox 'CLAUDE.md') | Should -BeFalse

        $secondClean = Export-AwakeAgentSkills -Path $script:agentSandbox -Clean -PassThru -InformationAction SilentlyContinue
        $secondClean.RemovedCount | Should -Be 0
        $secondClean.SkippedCount | Should -Be 3
    }


    It 'Keeps unrelated skills, edited exports, and user files even with -Clean -Force' {
        $agentsFile = Join-Path $script:agentSandbox 'AGENTS.md'
        [System.IO.File]::WriteAllText($agentsFile, 'User-owned instructions')
        Export-AwakeAgentSkills -Path $script:agentSandbox -InformationAction SilentlyContinue

        $claudeFile = Join-Path $script:agentSandbox 'CLAUDE.md'
        [System.IO.File]::AppendAllText($claudeFile, 'User edit')
        $otherSkill = Join-Path $script:agentSandbox '.agents\skills\other\SKILL.md'
        $null = [System.IO.Directory]::CreateDirectory((Split-Path -Path $otherSkill -Parent))
        [System.IO.File]::WriteAllText($otherSkill, 'Unrelated skill')

        $result = Export-AwakeAgentSkills -Path $script:agentSandbox -Clean -Force -PassThru -InformationAction SilentlyContinue
        $result.RemovedCount | Should -Be 1
        [System.IO.File]::ReadAllText($agentsFile) | Should -Be 'User-owned instructions'
        [System.IO.File]::ReadAllText($claudeFile) | Should -Match 'User edit'
        [System.IO.File]::ReadAllText($otherSkill) | Should -Be 'Unrelated skill'
    }

    It 'Does not adopt an older unmarked file or a copied export' {
        $source = Join-Path $script:agentSandbox 'source'
        $target = Join-Path $script:agentSandbox 'target'
        Export-AwakeAgentSkills -Path $source -InformationAction SilentlyContinue
        $null = [System.IO.Directory]::CreateDirectory($target)
        $legacyFile = Join-Path $target 'AGENTS.md'
        $original = [System.IO.File]::ReadAllText((Join-Path $source 'AGENTS.md'))
        $legacyText = $original -replace '(?m)^<!-- PSAwake export v1 sha256=[0-9A-F]{64} -->\n\z', ''
        [System.IO.File]::WriteAllText($legacyFile, $legacyText)
        $copy = Join-Path $target 'CLAUDE.md'
        Copy-Item -LiteralPath (Join-Path $source 'CLAUDE.md') -Destination $copy

        $result = Export-AwakeAgentSkills -Path $target -Clean -PassThru -InformationAction SilentlyContinue
        $result.RemovedCount | Should -Be 0
        [System.IO.File]::ReadAllText($legacyFile) | Should -BeExactly $legacyText
        Test-Path -LiteralPath $copy -PathType Leaf | Should -BeTrue
    }

    It 'Skips linked export paths for both cleanup and forced export' -Skip:($env:OS -ne 'Windows_NT') {
        $outside = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        $outsideFile = Join-Path $outside 'skills\keep-alive\SKILL.md'
        $null = [System.IO.Directory]::CreateDirectory((Split-Path -Path $outsideFile -Parent))
        [System.IO.File]::WriteAllText($outsideFile, 'Outside workspace')
        $junction = Join-Path $script:agentSandbox '.agents'
        $null = New-Item -Path $junction -ItemType Junction -Target $outside
        try {
            $result = Export-AwakeAgentSkills -Path $script:agentSandbox -Clean -PassThru -InformationAction SilentlyContinue
            $result.Results.Status | Should -Contain 'UnsafePath'
            $result = Export-AwakeAgentSkills -Path $script:agentSandbox -Force -PassThru -InformationAction SilentlyContinue
            $result.Results.Status | Should -Contain 'UnsafePath'
            [System.IO.File]::ReadAllText($outsideFile) | Should -Be 'Outside workspace'
        }
        finally {
            [System.IO.Directory]::Delete($junction)
        }
    }

    It 'Supports invocation through PSAwake.ps1 and Export-AwakeAgentSkills.ps1 wrappers' {
        $cliScript = Join-Path $script:repoRoot 'PSAwake.ps1'
        $wrapperScript = Join-Path $script:repoRoot 'Export-AwakeAgentSkills.ps1'

        $cliRes = & $cliScript -ExportAgentSkills -Path $script:agentSandbox -PassThru -InformationAction SilentlyContinue
        $cliRes.CreatedCount | Should -Be 3

        $wrapRes = & $wrapperScript -Path $script:agentSandbox -Force -PassThru -InformationAction SilentlyContinue
        $wrapRes.OverwrittenCount | Should -Be 3

        $cleanRes = & $cliScript -ExportAgentSkills -Path $script:agentSandbox -Clean -PassThru -InformationAction SilentlyContinue
        $cleanRes.RemovedCount | Should -Be 3
    }
}

Describe '15. Invoke-Build.ps1 Quality Gates & Coverage Enforcement' {
    BeforeAll {
        $script:invokeBuildPath = Join-Path $script:repoRoot 'Invoke-Build.ps1'
        $script:sandboxBuildDir = Join-Path $TestDrive 'SandboxRepo'
        New-Item -Path $script:sandboxBuildDir -ItemType Directory -Force | Out-Null

        $filesToCopy = @(
            'PSAwake.psd1',
            'PSAwake.psm1',
            'PSAwake.Types.ps1xml',
            'PSAwake.Format.ps1xml',
            'PSScriptAnalyzerSettings.psd1',
            'Build-PSAwakeInstaller.ps1',
            'README.md',
            'CHANGELOG.md'
        )
        foreach ($f in $filesToCopy) {
            $src = Join-Path $script:repoRoot $f
            if (Test-Path -LiteralPath $src -PathType Leaf) {
                Copy-Item -LiteralPath $src -Destination $script:sandboxBuildDir -Force
            }
        }
        $srcEnUs = Join-Path $script:repoRoot 'en-US'
        if (Test-Path -LiteralPath $srcEnUs -PathType Container) {
            Copy-Item -LiteralPath $srcEnUs -Destination $script:sandboxBuildDir -Recurse -Force
        }

        $sandboxPolicy = @'
@{
    AnalyzerVersion = '__ANALYZER__'
    PesterVersion = '__PESTER__'
    MinCoverage = 85
    Targets = @('PSAwake.psd1', 'PSAwake.psm1', 'tests/powershell/PSAwake.Tests.ps1')
    CoverageTargets = @('PSAwake.psm1')
}
'@
        $pins = Import-PowerShellDataFile -LiteralPath (Join-Path -Path $script:repoRoot -ChildPath 'PSAwake.BuildSettings.psd1')
        $sandboxPolicy = $sandboxPolicy.Replace('__ANALYZER__', $pins.AnalyzerVersion).Replace('__PESTER__', $pins.PesterVersion)
        Set-Content -LiteralPath (Join-Path -Path $script:sandboxBuildDir -ChildPath 'PSAwake.BuildSettings.psd1') -Value $sandboxPolicy -Encoding UTF8

        # The in-process fixture tests stub Invoke-Pester. Real Pester runs in a child.
        $null = New-Item -Path (Join-Path -Path $script:sandboxBuildDir -ChildPath 'tests/powershell') -ItemType Directory -Force
        Set-Content -LiteralPath (Join-Path -Path $script:sandboxBuildDir -ChildPath 'tests/powershell/PSAwake.Tests.ps1') -Value '# Sandbox test path fixture' -Encoding UTF8
    }

    It 'Executes fast static path with -SkipTests -SkipPackage -PassThru' {
        $fastResult = & $script:invokeBuildPath `
            -WorkspacePath $script:sandboxBuildDir `
            -SkipTests `
            -SkipPackage `
            -PassThru `
            -InformationAction SilentlyContinue

        $fastResult | Should -Not -BeNullOrEmpty
        $fastResult.Succeeded | Should -BeTrue
        $fastResult.CoveragePercent | Should -BeNullOrEmpty
        ($fastResult.Gates | Where-Object { $_.Gate -eq '3. Pester' }).Status | Should -Be 'SKIPPED'
    }

    It 'Runs format, lint, and packaging around a successful Pester result' {
        Mock -CommandName Invoke-Pester {
            [PSCustomObject]@{ Result = 'Passed'; FailedCount = 0; PassedCount = 1; TotalCount = 1 }
        }

        $sandboxTestPath = Join-Path $script:sandboxBuildDir 'tests/powershell/PSAwake.Tests.ps1'
        $rawSandboxTest = Get-Content -LiteralPath $sandboxTestPath -Raw
        Set-Content -LiteralPath $sandboxTestPath -Value ($rawSandboxTest + "    `r`n") -Encoding UTF8

        $fullResult = & $script:invokeBuildPath `
            -WorkspacePath $script:sandboxBuildDir `
            -FixEncoding `
            -Format `
            -Verbosity None `
            -PassThru `
            -InformationAction SilentlyContinue

        $fullResult | Should -Not -BeNullOrEmpty
        $fullResult.Succeeded | Should -BeTrue
        Test-Path -LiteralPath (Join-Path $script:sandboxBuildDir 'dist\Install-PSAwake.ps1') | Should -BeTrue
        Should -Invoke -CommandName Invoke-Pester -Times 1 -Exactly -Scope It
    }

    It 'Fails a read-only format check without changing fixture bytes' {
        $testPath = Join-Path -Path $script:sandboxBuildDir -ChildPath 'tests/powershell/PSAwake.Tests.ps1'
        $before = [System.IO.File]::ReadAllBytes($testPath)
        try {
            [System.IO.File]::WriteAllText($testPath, "if (`$true) {`nWrite-Output 'fixture'`n}`n")
            $hash = (Get-FileHash -LiteralPath $testPath -Algorithm SHA256).Hash
            {
                & $script:invokeBuildPath -WorkspacePath $script:sandboxBuildDir -CheckFormat -SkipTests -SkipPackage
            } | Should -Throw '*Formatting drift*'
            (Get-FileHash -LiteralPath $testPath -Algorithm SHA256).Hash | Should -BeExactly $hash
        }
        finally {
            [System.IO.File]::WriteAllBytes($testPath, $before)
        }
    }

    It 'Writes tagged test and coverage reports using the same test gate' {
        # Exercise real NUnit/JaCoCo export in a clean engine, not inside the active Pester run.
        $reportRoot = Join-Path -Path $TestDrive -ChildPath 'TaggedReports'
        $null = New-Item -Path $reportRoot -ItemType Directory
        $pins = Import-PowerShellDataFile -LiteralPath (Join-Path -Path $script:repoRoot -ChildPath 'PSAwake.BuildSettings.psd1')
        $fixturePolicy = @"
@{
    AnalyzerVersion = '$($pins.AnalyzerVersion)'
    PesterVersion = '$($pins.PesterVersion)'
    MinCoverage = $($pins.MinCoverage)
    Targets = @('CoverageProbe.ps1')
    CoverageTargets = @('CoverageProbe.ps1')
}
"@
        $fixtureTest = @'
Describe 'Tagged report fixture' {
    It 'executes the coverage target' {
        & (Join-Path -Path $PSScriptRoot -ChildPath '../../CoverageProbe.ps1') | Should -Be 'covered'
    }
}
'@
        Set-Content -LiteralPath (Join-Path -Path $reportRoot -ChildPath 'PSAwake.BuildSettings.psd1') -Value $fixturePolicy -Encoding UTF8
        $null = New-Item -Path (Join-Path -Path $reportRoot -ChildPath 'tests/powershell') -ItemType Directory -Force
        Set-Content -LiteralPath (Join-Path -Path $reportRoot -ChildPath 'tests/powershell/PSAwake.Tests.ps1') -Value $fixtureTest -Encoding UTF8
        Set-Content -LiteralPath (Join-Path -Path $reportRoot -ChildPath 'CoverageProbe.ps1') -Value "Write-Output 'covered'" -Encoding UTF8

        $engineName = if ($PSEdition -eq 'Desktop') { 'powershell.exe' } elseif ($env:OS -eq 'Windows_NT') { 'pwsh.exe' } else { 'pwsh' }
        $enginePath = Join-Path -Path $PSHOME -ChildPath $engineName
        $child = & {
            # Capture child stderr on both editions without changing the parent's preferences.
            $ErrorActionPreference = 'Continue'
            Set-Variable -Name PSNativeCommandUseErrorActionPreference -Value $false
            Push-Location -LiteralPath $reportRoot
            try {
                $output = & $enginePath -NoLogo -NoProfile -NonInteractive -File $script:invokeBuildPath `
                    -WorkspacePath $reportRoot -SkipStatic -SkipPackage -Coverage -ReportTag fixture -Verbosity Normal 2>&1
                [PSCustomObject]@{ ExitCode = $LASTEXITCODE; Output = $output -join "`n" }
            }
            finally {
                Pop-Location
            }
        }
        if ($child.ExitCode -ne 0) { throw "Tagged report build exited $($child.ExitCode):`n$($child.Output)" }

        $reportRoots = @{
            'test-results-fixture.xml' = 'test-results'
            'coverage-fixture.xml'     = 'report'
        }
        $xmlSettings = [System.Xml.XmlReaderSettings]::new()
        $xmlSettings.DtdProcessing = [System.Xml.DtdProcessing]::Ignore
        $xmlSettings.XmlResolver = $null
        foreach ($reportName in $reportRoots.Keys) {
            $reportPath = Join-Path -Path $reportRoot -ChildPath $reportName
            $reader = [System.Xml.XmlReader]::Create($reportPath, $xmlSettings)
            try {
                $xmlReport = [System.Xml.XmlDocument]::new()
                $xmlReport.Load($reader)
                $xmlReport.DocumentElement.PSBase.LocalName | Should -BeExactly $reportRoots[$reportName]
            }
            finally {
                $reader.Dispose()
            }
        }
    }

    It 'Reports missed commands and accepts measured coverage at the 85 percent floor' {
        Mock -CommandName Invoke-Pester {
            [PSCustomObject]@{
                Result       = 'Passed'
                FailedCount  = 0
                PassedCount  = 2
                TotalCount   = 2
                CodeCoverage = [PSCustomObject]@{
                    CoveragePercent = 85.0
                    CommandsMissed  = @(
                        [PSCustomObject]@{ File = 'CoverageProbe.ps1'; Function = 'Invoke-Probe'; Line = 2; Command = 'throw' }
                    )
                }
            }
        }

        Mock -CommandName Test-ModuleManifest { throw 'The static manifest gate should not run.' }
        $expectedVersion = (Read-ManifestHashtable -Path (Join-Path -Path $script:sandboxBuildDir -ChildPath 'PSAwake.psd1')).ModuleVersion

        $buildResult = & $script:invokeBuildPath `
            -WorkspacePath $script:sandboxBuildDir `
            -SkipStatic `
            -SkipPackage `
            -Coverage `
            -ShowMissed `
            -Verbosity None `
            -PassThru `
            -InformationVariable buildMessages

        $buildResult.Succeeded | Should -BeTrue
        $buildResult.Version | Should -BeExactly $expectedVersion
        Should -Invoke -CommandName Test-ModuleManifest -Times 0 -Exactly -Scope It
        $buildResult.CoveragePercent | Should -Be 85
        ($buildMessages.MessageData -join "`n") | Should -Match 'CoverageProbe\.ps1'
        Should -Invoke -CommandName Invoke-Pester -Times 1 -Exactly -Scope It
    }

    It 'Returns a null build version when a skip-static workspace has no manifest' {
        $workspace = Join-Path -Path $TestDrive -ChildPath 'ManifestlessBuild'
        $null = New-Item -Path $workspace -ItemType Directory
        Copy-Item -LiteralPath (Join-Path -Path $script:sandboxBuildDir -ChildPath 'PSAwake.BuildSettings.psd1') -Destination $workspace
        $null = New-Item -Path (Join-Path -Path $workspace -ChildPath 'tests/powershell') -ItemType Directory -Force
        Set-Content -LiteralPath (Join-Path -Path $workspace -ChildPath 'tests/powershell/PSAwake.Tests.ps1') -Value '# Sandbox test path fixture' -Encoding UTF8
        Mock -CommandName Invoke-Pester {
            [PSCustomObject]@{ Result = 'Passed'; FailedCount = 0; PassedCount = 1; TotalCount = 1 }
        }

        $buildResult = & $script:invokeBuildPath -WorkspacePath $workspace -SkipStatic -SkipPackage -PassThru -Verbosity None
        $buildResult.Succeeded | Should -BeTrue
        $buildResult.PSObject.Properties.Name | Should -Contain 'Version'
        ($null -eq $buildResult.Version) | Should -BeTrue
        Should -Invoke -CommandName Invoke-Pester -Times 1 -Exactly -Scope It
    }

    It 'Rejects coverage below the floor when Pester supplies counts rather than a percentage' {
        Mock -CommandName Invoke-Pester {
            [PSCustomObject]@{
                Result       = 'Passed'
                FailedCount  = 0
                PassedCount  = 2
                TotalCount   = 2
                CodeCoverage = [PSCustomObject]@{
                    CommandsAnalyzedCount = 100
                    CommandsExecutedCount = 84
                    MissedCommands        = @()
                }
            }
        }
        {
            & $script:invokeBuildPath `
                -WorkspacePath $script:sandboxBuildDir `
                -SkipStatic `
                -SkipPackage `
                -Coverage `
                -Verbosity None `
                -InformationAction SilentlyContinue
        } | Should -Throw '*84% is below target 85%*'
        Should -Invoke -CommandName Invoke-Pester -Times 1 -Exactly -Scope It
    }

    It 'Reports a Pester failure before interpreting coverage' {
        Mock -CommandName Invoke-Pester {
            [PSCustomObject]@{ Result = 'Failed'; FailedCount = 1; PassedCount = 1; TotalCount = 2 }
        }
        {
            & $script:invokeBuildPath -WorkspacePath $script:sandboxBuildDir -SkipStatic -SkipPackage -Coverage -Verbosity None
        } | Should -Throw '*Failed; 1 of 2 tests passed*'
        Should -Invoke -CommandName Invoke-Pester -Times 1 -Exactly -Scope It
    }
}

Describe '16. Verified Release Bootstrap' -Skip:($env:OS -ne 'Windows_NT') {
    BeforeAll {
        $script:bootstrap = Join-Path $script:repoRoot 'Install-PSAwakeVerified.ps1'
    }

    BeforeEach {
        # Mocks called by the bootstrap run in a different script scope.
        # Use TestDrive files to share fixture paths and preserve exact download bytes.
        $fixtureRoot = Join-Path -Path $TestDrive -ChildPath 'VerifiedRelease'
        $null = [System.IO.Directory]::CreateDirectory($fixtureRoot)
        # Use a physical path: Set-Content can misresolve a new file on TestDrive: on Windows.
        $cosignPath = Join-Path -Path $fixtureRoot -ChildPath 'fake-cosign.cmd'
        Set-Content -LiteralPath $cosignPath -Value '@exit /b 0' -Encoding Ascii -ErrorAction Stop
        $payloadPath = Join-Path -Path $fixtureRoot -ChildPath 'Install-PSAwake.ps1'
        $payload = 'param([string]$Scope, [switch]$NoImport) "fixture-install:$Scope/$NoImport"'
        [System.IO.File]::WriteAllText($payloadPath, $payload)
        $fixtureHash = (Get-FileHash -LiteralPath $payloadPath -Algorithm SHA256).Hash.ToLowerInvariant()
        [System.IO.File]::WriteAllText((Join-Path -Path $fixtureRoot -ChildPath 'SHA256SUMS.txt'), "$fixtureHash  Install-PSAwake.ps1`n")
        [System.IO.File]::WriteAllText((Join-Path -Path $fixtureRoot -ChildPath 'SHA256SUMS.txt.sigstore.json'), '{}')

        Mock -CommandName Get-Command -MockWith { Microsoft.PowerShell.Core\Get-Command @PesterBoundParameters }
        Mock -CommandName Get-Command -ParameterFilter { $Name -eq 'cosign.exe' } -MockWith {
            $drive = Get-PSDrive -Name TestDrive -PSProvider FileSystem -ErrorAction Stop
            $cosignPath = Join-Path -Path $drive.Root -ChildPath 'VerifiedRelease\fake-cosign.cmd'
            $fixture = Get-Item -LiteralPath $cosignPath -ErrorAction Stop
            [PSCustomObject]@{ Path = $fixture.FullName }
        }
        Mock -CommandName Invoke-RestMethod -MockWith { [PSCustomObject]@{ tag_name = 'v2.3.0' } }
        Mock -CommandName Invoke-WebRequest -MockWith {
            $asset = switch -Wildcard ($Uri.ToString()) {
                '*/releases/download/v2.3.0/SHA256SUMS.txt' { 'SHA256SUMS.txt' }
                '*/releases/download/v2.3.0/SHA256SUMS.txt.sigstore.json' { 'SHA256SUMS.txt.sigstore.json' }
                '*/releases/download/v2.3.0/Install-PSAwake.ps1' { 'Install-PSAwake.ps1' }
                default { throw "Unexpected fixture download: $Uri" }
            }
            $drive = Get-PSDrive -Name TestDrive -PSProvider FileSystem -ErrorAction Stop
            $fixtureRoot = Join-Path -Path $drive.Root -ChildPath 'VerifiedRelease'
            $source = Join-Path -Path $fixtureRoot -ChildPath $asset
            Copy-Item -LiteralPath $source -Destination $OutFile -ErrorAction Stop
        }
        Mock -CommandName Read-Host -MockWith { 'INSTALL' }
    }

    It 'Resolves latest once and does not prompt or execute when verifying only' {
        $result = & $script:bootstrap -VerifyOnly
        $result | Should -BeNullOrEmpty
        Should -Invoke -CommandName Invoke-RestMethod -Times 1 -Exactly -Scope It
        Should -Invoke -CommandName Read-Host -Times 0 -Exactly -Scope It
    }

    It 'Passes current-user and no-import options after approval for an explicit tag' {
        & $script:bootstrap -Tag 'v2.3.0' | Should -Be 'fixture-install:CurrentUser/True'
        Should -Invoke -CommandName Invoke-RestMethod -Times 0 -Exactly -Scope It
    }

    It 'Does not execute the verified installer when approval is declined' {
        Mock -CommandName Read-Host -MockWith { '' }
        $result = & $script:bootstrap -Tag 'v2.3.0'
        $result | Should -BeNullOrEmpty
    }

    It 'Stops on a nonzero verifier exit before requesting the installer' {
        Set-Variable -Name PSNativeCommandUseErrorActionPreference -Value $false
        $cosignPath = Join-Path -Path $TestDrive -ChildPath 'VerifiedRelease\fake-cosign.cmd'
        Set-Content -LiteralPath $cosignPath -Value '@exit /b 1' -Encoding Ascii -ErrorAction Stop
        { & $script:bootstrap -Tag 'v2.3.0' } | Should -Throw '*Cosign could not verify the checksum manifest*'
        Should -Invoke -CommandName Invoke-WebRequest -Times 2 -Exactly -Scope It
        Should -Invoke -CommandName Read-Host -Times 0 -Exactly -Scope It
    }

    It 'Rejects changed installer bytes before prompting' {
        $payloadPath = Join-Path -Path $TestDrive -ChildPath 'VerifiedRelease/Install-PSAwake.ps1'
        [System.IO.File]::AppendAllText($payloadPath, ' # bytes changed after the manifest was generated')
        { & $script:bootstrap -Tag 'v2.3.0' } | Should -Throw '*SHA-256*'
        Should -Invoke -CommandName Read-Host -Times 0 -Exactly -Scope It
    }
}

Describe '17. Staged formatting is non-mutating' {
    It 'Reads only the staged text and preserves staged and unstaged bytes on pass and failure' {
        $repo = Join-Path -Path $TestDrive -ChildPath 'PartialCommit'
        $null = [System.IO.Directory]::CreateDirectory($repo)
        $null = & git -C $repo init --quiet
        if ($LASTEXITCODE -ne 0) { throw 'Could not initialize hook fixture.' }
        $rootPolicy = Import-PowerShellDataFile -LiteralPath (Join-Path -Path $script:repoRoot -ChildPath 'PSAwake.BuildSettings.psd1')
        $policy = Join-Path -Path $repo -ChildPath 'PSAwake.BuildSettings.psd1'
        $settings = Join-Path -Path $script:repoRoot -ChildPath 'PSScriptAnalyzerSettings.psd1'
        Copy-Item -LiteralPath $settings -Destination $repo
        [System.IO.File]::WriteAllText($policy, "@{ AnalyzerVersion = '$($rootPolicy.AnalyzerVersion)'; Targets = @('fixture.ps1') }")
        $fixture = Join-Path -Path $repo -ChildPath 'fixture.ps1'
        $checker = Join-Path -Path $script:repoRoot -ChildPath 'tools/Test-PSAwakeStagedFormatting.ps1'
        $indexPath = Join-Path -Path $repo -ChildPath '.git/index'
        # Use multiline indentation drift, which is covered by the shared formatter rules.
        $clean = "if (`$true) {`n    Write-Output 'fixture'`n}"
        $drift = "if (`$true) {`nWrite-Output 'fixture'`n}"
        foreach ($expectedPass in @($true, $false)) {
            $staged = if ($expectedPass) { $clean } else { $drift }
            $unstaged = if ($expectedPass) { $drift } else { $clean }
            [System.IO.File]::WriteAllText($fixture, "$staged`n")
            & git -C $repo -c core.autocrlf=false add -- PSAwake.BuildSettings.psd1 PSScriptAnalyzerSettings.psd1 fixture.ps1
            if ($LASTEXITCODE -ne 0) { throw 'Could not stage hook fixture.' }
            [System.IO.File]::WriteAllText($fixture, "$unstaged`n")
            $indexHash = (Get-FileHash -LiteralPath $indexPath -Algorithm SHA256).Hash
            $fileHash = (Get-FileHash -LiteralPath $fixture -Algorithm SHA256).Hash
            if ($expectedPass) {
                { & $checker -RepositoryPath $repo } | Should -Not -Throw
            }
            else {
                { & $checker -RepositoryPath $repo } | Should -Throw '*Staged formatting differs*'
            }
            (Get-FileHash -LiteralPath $fixture -Algorithm SHA256).Hash | Should -BeExactly $fileHash
            (Get-FileHash -LiteralPath $indexPath -Algorithm SHA256).Hash | Should -BeExactly $indexHash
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

    It 'Restores state before attempting the final progress update' {
        Mock -ModuleName PSAwake Write-Progress { throw 'Progress renderer failed' } -ParameterFilter { $Completed }
        { Start-Awake -Seconds 1 -Quiet } | Should -Throw '*Progress renderer failed*'
        ($script:awakeHistory -join ',') | Should -Be '2147483649,2147483648'
        (Get-AwakeStatus).IsSessionActive | Should -BeFalse
    }
}
