#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }

BeforeAll {
    . (Join-Path -Path $PSScriptRoot -ChildPath 'PSAwake.TestSetup.ps1')
    $script:formatPath = Join-Path $script:repoRoot 'PSAwake.Format.ps1xml'
    $script:typesPath = Join-Path $script:repoRoot 'PSAwake.Types.ps1xml'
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

        It 'Treats an away-mode-only OS request as awake without marking this thread active' {
            Mock -ModuleName PSAwake Initialize-AwakeInterop {}
            Mock -ModuleName PSAwake Invoke-Win32GetSystemExecutionState { return [uint32]64 }

            $status = Get-AwakeStatus
            $status.IsSessionActive | Should -BeFalse
            $status.OSAwayMode | Should -BeTrue
            $status.IsAnyAwake | Should -BeTrue
            $status.PromptBadge | Should -BeExactly '[OS:AWAKE]'
        }

        It 'Projects exactly the documented Summary fields via Select-Object' {
            Mock -ModuleName PSAwake Initialize-AwakeInterop {}
            Mock -ModuleName PSAwake Invoke-Win32GetSystemExecutionState { return [uint32]0 }

            $projected = Get-AwakeStatus | Select-Object -Property Summary
            ($projected.PSObject.Properties.Name -join ',') | Should -BeExactly 'IsSessionActive,SessionMode,NestingDepth,RemainingFormatted,OSSystemRequired,OSDisplayRequired,OperationName'
        }
    }


}
