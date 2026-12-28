#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }

BeforeAll {
    . (Join-Path -Path $PSScriptRoot -ChildPath 'PSAwake.TestSetup.ps1')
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
        It 'Compiles Install-PSAwake.ps1 as UTF-8 with BOM, valid AST, and matching ModuleVersion' {
            $expectedVersion = (Read-ManifestHashtable -Path $script:manifestPath).ModuleVersion

            $script:builtArtifact          | Should -Not -BeNullOrEmpty
            $script:builtArtifact.FullName | Should -Be $script:distInstaller
            Test-Path -LiteralPath $script:distInstaller | Should -BeTrue

            $rawBytes = [System.IO.File]::ReadAllBytes($script:distInstaller)
            $hasBom = ($rawBytes.Length -ge 3 -and $rawBytes[0] -eq 0xEF -and $rawBytes[1] -eq 0xBB -and $rawBytes[2] -eq 0xBF)
            $hasBom | Should -BeTrue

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

            foreach ($reqFile in @('PSAwake.psd1', 'PSAwake.Worker.ps1', 'PSAwake.Types.ps1xml', 'PSAwake.Format.ps1xml', 'en-US\about_PSAwake.help.txt')) {
                Copy-Item -LiteralPath (Join-Path $script:repoRoot $reqFile) -Destination (Join-Path $badSyntaxSrc $reqFile) -Force
            }
            Set-Content -LiteralPath (Join-Path $badSyntaxSrc 'PSAwake.psm1') -Value 'function Broken-Syntax { if ($true) {'

            { & $script:buildScriptPath -SourcePath $badSyntaxSrc -OutputPath (Join-Path $badSyntaxSrc 'out.ps1') } |
                Should -Throw '*Syntax error(s) in PSAwake.psm1*'
        }
    }

    Context 'Installer payload inventory and encoding' {
        BeforeEach {
            $script:fixtureSource = Join-Path -Path $TestDrive -ChildPath ([guid]::NewGuid().ToString('N'))
            $inventory = (Read-ManifestHashtable -Path $script:manifestPath).FileList
            foreach ($entry in $inventory) {
                $destination = Join-Path -Path $script:fixtureSource -ChildPath $entry
                $null = [System.IO.Directory]::CreateDirectory((Split-Path -Path $destination -Parent))
                Copy-Item -LiteralPath (Join-Path -Path $script:repoRoot -ChildPath $entry) -Destination $destination
            }
            $script:fixtureInstaller = Join-Path -Path $script:fixtureSource -ChildPath 'Install-PSAwake.ps1'
        }

        It 'Rejects a manifest-referenced file omitted from FileList even if it exists on disk' {
            $manifest = Join-Path -Path $script:fixtureSource -ChildPath 'PSAwake.psd1'
            $raw = [System.IO.File]::ReadAllText($manifest)
            # The types file also appears in TypesToProcess; edit only FileList.
            $fileList = [regex]::Match($raw, '(?ms)^[ \t]*FileList[ \t]*=[ \t]*@\((?<entries>.*?)(?=^[ \t]*\))')
            $fileList.Success | Should -BeTrue -Because 'the fixture must contain a FileList block'
            $entries = $fileList.Groups['entries']
            $remaining = $entries.Value -creplace "(?m)^[ \t]*'PSAwake[.]Types[.]ps1xml'[ \t]*,?[ \t]*\r?\n", ''
            $updated = $raw.Remove($entries.Index, $entries.Length).Insert($entries.Index, $remaining)
            [System.IO.File]::WriteAllText($manifest, $updated, [System.Text.UTF8Encoding]::new($false))
            $fixtureManifest = Import-PowerShellDataFile -LiteralPath $manifest
            $fixtureManifest.FileList | Should -Not -Contain 'PSAwake.Types.ps1xml'
            $fixtureManifest.TypesToProcess | Should -Contain 'PSAwake.Types.ps1xml'
            Test-Path -LiteralPath (Join-Path -Path $script:fixtureSource -ChildPath 'PSAwake.Types.ps1xml') |
                Should -BeTrue
            { & $script:buildScriptPath -SourcePath $script:fixtureSource -OutputPath $script:fixtureInstaller } |
                Should -Throw "*FileList*missing 'PSAwake.Types.ps1xml'*"
            Test-Path -LiteralPath $script:fixtureInstaller | Should -BeFalse
        }

        # PKG-01: FR-09.1
        It 'PKG-01 Rejects an ambiguous Windows payload entry (<Entry>) before compiling' -TestCases @(
            @{ Entry = 'PSAwake.psm1'; ErrorPattern = '*FileList*duplicate*' }
            @{ Entry = 'PSAWAKE.PSM1'; ErrorPattern = '*FileList*duplicate*' }
            @{ Entry = 'PSAWAKE.PSM1/extra.txt'; ErrorPattern = '*FileList*overlapping*' }
            @{ Entry = 'en-US./about_PSAwake.help.txt'; ErrorPattern = '*Invalid*FileList*' }
            @{ Entry = 'PSAwake.psm1.'; ErrorPattern = '*Invalid*FileList*' }
            @{ Entry = 'en-US/aux.txt'; ErrorPattern = '*Invalid*FileList*' }
        ) {
            param($Entry, $ErrorPattern)
            $manifest = Join-Path -Path $script:fixtureSource -ChildPath 'PSAwake.psd1'
            $raw = [System.IO.File]::ReadAllText($manifest)
            $opening = [regex]::Match($raw, '(?m)^[ \t]*FileList[ \t]*=[ \t]*@\(')
            $opening.Success | Should -BeTrue
            $updated = $raw.Insert($opening.Index + $opening.Length, "`r`n        '$Entry'")
            [System.IO.File]::WriteAllText($manifest, $updated, [System.Text.UTF8Encoding]::new($false))

            { & $script:buildScriptPath -SourcePath $script:fixtureSource -OutputPath $script:fixtureInstaller } |
                Should -Throw $ErrorPattern
            Test-Path -LiteralPath $script:fixtureInstaller | Should -BeFalse
        }

        It 'Round-trips non-ASCII help and typographic apostrophes from the saved installer' -Skip:($env:OS -ne 'Windows_NT') {
            $relativeHelp = 'en-US/about_PSAwake.help.txt'
            $helpPath = Join-Path -Path $script:fixtureSource -ChildPath $relativeHelp
            $sample = "Caf$([char]0x00E9); owner$([char]0x2019)s notes; $([char]0x4E2D)."
            [System.IO.File]::AppendAllText($helpPath, "`n$sample`n", [System.Text.UTF8Encoding]::new($false))
            $original = [System.IO.File]::ReadAllText($helpPath)
            $expected = ($original -replace "\r?\n", "`r`n").TrimEnd() + "`r`n"
            $null = & $script:buildScriptPath -SourcePath $script:fixtureSource -OutputPath $script:fixtureInstaller

            $documents = Join-Path -Path $script:fixtureSource -ChildPath 'Documents'
            $edition = if ($PSEdition -eq 'Desktop') { 'Desktop' } else { 'Core' }
            $moduleDir = if ($edition -eq 'Desktop') { 'WindowsPowerShell' } else { 'PowerShell' }
            $version = (Read-ManifestHashtable -Path $script:manifestPath).ModuleVersion
            & $script:fixtureInstaller -Edition $edition -DocumentsRoot $documents -NoImport
            $installedHelp = Join-Path -Path $documents -ChildPath "$moduleDir/Modules/PSAwake/$version/$relativeHelp"
            [System.IO.File]::ReadAllText($installedHelp) | Should -BeExactly $expected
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

                foreach ($f in @('PSAwake.psd1', 'PSAwake.psm1', 'PSAwake.Worker.ps1', 'PSAwake.Types.ps1xml', 'PSAwake.Format.ps1xml', 'en-US\about_PSAwake.help.txt')) {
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

        It 'Retries a transient Core activation denial after Desktop has installed' {
            $documents = Join-Path -Path $script:sandboxRoot -ChildPath 'TransientActivation'
            $version = (Read-ManifestHashtable -Path $script:manifestPath).ModuleVersion
            $desktop = Join-Path -Path $documents -ChildPath "WindowsPowerShell/Modules/PSAwake/$version"
            $core = Join-Path -Path $documents -ChildPath "PowerShell/Modules/PSAwake/$version"
            Mock -CommandName Rename-Item -MockWith {
                $rename = Get-Command -Name 'Microsoft.PowerShell.Management\Rename-Item' -CommandType Cmdlet
                & $rename @PesterBoundParameters
            }
            Mock -CommandName Rename-Item -ParameterFilter {
                $LiteralPath -match '[\\/]PowerShell[\\/]Modules[\\/]PSAwake[\\/]\.staging-'
            } -MockWith {
                # Mock bodies can run from the generated installer rather than this test's script scope.
                # Track the first attempt with a sibling marker, outside the verified staging payload.
                $marker = Join-Path -Path ([System.IO.Path]::GetDirectoryName([string]$LiteralPath)) -ChildPath '.fixture-core-activation-attempt'
                if (-not [System.IO.File]::Exists($marker)) {
                    [System.IO.File]::WriteAllText($marker, '')
                    throw [System.IO.IOException]::new('Fixture transient activation denial.', -2147024891)
                }
                $rename = Get-Command -Name 'Microsoft.PowerShell.Management\Rename-Item' -CommandType Cmdlet
                & $rename @PesterBoundParameters
            }
            Mock -CommandName Start-Sleep {}

            & $script:distInstaller -DocumentsRoot $documents -Edition All -NoImport -ErrorAction Stop

            Should -Invoke -CommandName Rename-Item -Times 2 -Exactly -ParameterFilter {
                $LiteralPath -match '[\\/]PowerShell[\\/]Modules[\\/]PSAwake[\\/]\.staging-'
            }
            Should -Invoke -CommandName Start-Sleep -Times 1 -Exactly -ParameterFilter { $Milliseconds -eq 100 }
            Test-Path -LiteralPath (Join-Path -Path $desktop -ChildPath 'PSAwake.psd1') -PathType Leaf | Should -BeTrue
            Test-Path -LiteralPath (Join-Path -Path $core -ChildPath 'PSAwake.psd1') -PathType Leaf | Should -BeTrue
            @(Get-ChildItem -LiteralPath (Split-Path -Path $core -Parent) -Directory -Force -Filter '.staging-*').Count | Should -Be 0
        }

        It 'Restores the prior version when activation fails with <Failure>' -ForEach @(
            @{ Failure = 'persistent access denial'; Attempts = 4 }
            @{ Failure = 'a non-retryable I/O error'; Attempts = 1 }
        ) {
            $documents = Join-Path -Path $script:sandboxRoot -ChildPath ([guid]::NewGuid().ToString('N'))
            $version = (Read-ManifestHashtable -Path $script:manifestPath).ModuleVersion
            $moduleRoot = Join-Path -Path $documents -ChildPath 'PowerShell/Modules/PSAwake'
            $versionDir = Join-Path -Path $moduleRoot -ChildPath $version
            & $script:distInstaller -DocumentsRoot $documents -Edition Core -NoImport -ErrorAction Stop
            $sentinel = Join-Path -Path $versionDir -ChildPath 'previous-version.txt'
            [System.IO.File]::WriteAllText($sentinel, 'previous version')
            Mock -CommandName Rename-Item -MockWith {
                $rename = Get-Command -Name 'Microsoft.PowerShell.Management\Rename-Item' -CommandType Cmdlet
                & $rename @PesterBoundParameters
            }
            if ($Attempts -eq 4) {
                Mock -CommandName Rename-Item -ParameterFilter { $LiteralPath -match '[\\/]\.staging-' } -MockWith {
                    throw [System.IO.IOException]::new('Fixture activation failure.', -2147024891)
                }
            }
            else {
                Mock -CommandName Rename-Item -ParameterFilter { $LiteralPath -match '[\\/]\.staging-' } -MockWith {
                    throw [System.IO.IOException]::new('Fixture activation failure.', -2147024784)
                }
            }
            Mock -CommandName Start-Sleep {}

            {
                & $script:distInstaller -DocumentsRoot $documents -Edition Core -NoImport -ErrorAction Stop
            } | Should -Throw '*Fixture activation failure*'

            Should -Invoke -CommandName Rename-Item -Times $Attempts -Exactly -ParameterFilter { $LiteralPath -match '[\\/]\.staging-' }
            Should -Invoke -CommandName Start-Sleep -Times ($Attempts - 1) -Exactly
            if ($Attempts -eq 4) {
                Should -Invoke -CommandName Start-Sleep -Times 1 -Exactly -ParameterFilter { $Milliseconds -eq 100 }
                Should -Invoke -CommandName Start-Sleep -Times 1 -Exactly -ParameterFilter { $Milliseconds -eq 250 }
                Should -Invoke -CommandName Start-Sleep -Times 1 -Exactly -ParameterFilter { $Milliseconds -eq 500 }
            }
            [System.IO.File]::ReadAllText($sentinel) | Should -BeExactly 'previous version'
            @(Get-ChildItem -LiteralPath $moduleRoot -Directory -Force | Where-Object { $_.Name -match '^\.(staging|backup)-' }).Count | Should -Be 0
        }

        It 'Does not retry or overwrite a destination that appears during activation' {
            $documents = Join-Path -Path $script:sandboxRoot -ChildPath 'OccupiedActivation'
            $version = (Read-ManifestHashtable -Path $script:manifestPath).ModuleVersion
            $moduleRoot = Join-Path -Path $documents -ChildPath 'PowerShell/Modules/PSAwake'
            $versionDir = Join-Path -Path $moduleRoot -ChildPath $version
            $sentinel = Join-Path -Path $versionDir -ChildPath 'other-install.txt'
            Mock -CommandName Rename-Item -ParameterFilter { $LiteralPath -match '[\\/]\.staging-' } -MockWith {
                $destination = Join-Path -Path ([System.IO.Path]::GetDirectoryName([string]$LiteralPath)) -ChildPath $NewName
                $null = [System.IO.Directory]::CreateDirectory($destination)
                $otherInstall = Join-Path -Path $destination -ChildPath 'other-install.txt'
                [System.IO.File]::WriteAllText($otherInstall, 'other installation')
                throw [System.IO.IOException]::new('Fixture activation collision.', -2147024891)
            }
            Mock -CommandName Start-Sleep {}

            {
                & $script:distInstaller -DocumentsRoot $documents -Edition Core -NoImport -ErrorAction Stop
            } | Should -Throw '*Fixture activation collision*'

            Should -Invoke -CommandName Rename-Item -Times 1 -Exactly -ParameterFilter { $LiteralPath -match '[\\/]\.staging-' }
            Should -Invoke -CommandName Start-Sleep -Times 0 -Exactly
            [System.IO.File]::ReadAllText($sentinel) | Should -BeExactly 'other installation'
            @(Get-ChildItem -LiteralPath $moduleRoot -Directory -Force -Filter '.staging-*').Count | Should -Be 0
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
            if ($rel -like '*SKILL.md') {
                $text | Should -Match '\A---\nname: keep-alive\ndescription: [^\n]+\n---\n'
            }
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

    It 'Reuses the loaded checkout module without releasing the outer wake request' {
        Mock -ModuleName PSAwake Initialize-AwakeInterop {}
        Mock -ModuleName PSAwake Invoke-Win32GetSystemExecutionState { return [uint32]0 }
        $script:wrapperFlags = [System.Collections.Generic.List[uint32]]::new()
        Mock -ModuleName PSAwake Invoke-Win32SetExecutionState {
            $script:wrapperFlags.Add($RawFlags)
            return [uint32]2147483648
        }

        $cliScript = Join-Path -Path $script:repoRoot -ChildPath 'PSAwake.ps1'
        $wrapperScript = Join-Path -Path $script:repoRoot -ChildPath 'Export-AwakeAgentSkills.ps1'
        Invoke-WithAwake -Quiet -DisplayOn -ScriptBlock {
            $status = & $cliScript
            $status.IsSessionActive | Should -BeTrue
            $status.NestingDepth | Should -Be 1
            & $cliScript -ExportAgentSkills -Path $script:agentSandbox -InformationAction SilentlyContinue
            (Get-AwakeStatus -Quiet) | Should -BeTrue
            & $wrapperScript -Path $script:agentSandbox -Force -InformationAction SilentlyContinue
            (Get-AwakeStatus -Quiet) | Should -BeTrue
            $script:wrapperFlags.Count | Should -Be 1
        }

        ($script:wrapperFlags -join ',') | Should -Be '2147483651,2147483648'
        (Get-AwakeStatus -Quiet) | Should -BeFalse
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

        # Use the same runtime inventory as the installer so new manifest files reach the fixture.
        $runtimeFiles = (Read-ManifestHashtable -Path $script:manifestPath).FileList
        $filesToCopy = @($runtimeFiles) + @(
            'PSScriptAnalyzerSettings.psd1',
            'Build-PSAwakeInstaller.ps1',
            'README.md',
            'CHANGELOG.md'
        )
        foreach ($relativePath in $filesToCopy) {
            $source = Join-Path -Path $script:repoRoot -ChildPath $relativePath
            $destination = Join-Path -Path $script:sandboxBuildDir -ChildPath $relativePath
            $null = [System.IO.Directory]::CreateDirectory((Split-Path -Path $destination -Parent))
            Copy-Item -LiteralPath $source -Destination $destination -Force -ErrorAction Stop
        }

        $sandboxPolicy = @'
@{
    AnalyzerVersion = '__ANALYZER__'
    PesterVersion = '__PESTER__'
    MinCoverage = 85
    Targets = @('PSAwake.psd1', 'PSAwake.psm1', 'tests/powershell/PSAwake.Fixture.Tests.ps1')
    TestTargets = @('tests/powershell/PSAwake.Fixture.Tests.ps1')
    CoverageTargets = @('PSAwake.psm1')
}
'@
        $pins = Import-PowerShellDataFile -LiteralPath (Join-Path -Path $script:repoRoot -ChildPath 'PSAwake.BuildSettings.psd1')
        $sandboxPolicy = $sandboxPolicy.Replace('__ANALYZER__', $pins.AnalyzerVersion).Replace('__PESTER__', $pins.PesterVersion)
        Set-Content -LiteralPath (Join-Path -Path $script:sandboxBuildDir -ChildPath 'PSAwake.BuildSettings.psd1') -Value $sandboxPolicy -Encoding UTF8

        # The in-process fixture tests stub Invoke-Pester. Real Pester runs in a child.
        $null = New-Item -Path (Join-Path -Path $script:sandboxBuildDir -ChildPath 'tests/powershell') -ItemType Directory -Force
        Set-Content -LiteralPath (Join-Path -Path $script:sandboxBuildDir -ChildPath 'tests/powershell/PSAwake.Fixture.Tests.ps1') -Value '# Sandbox test path fixture' -Encoding UTF8
    }

    It 'Stages each runtime file at its manifest-relative path' {
        foreach ($relativePath in (Read-ManifestHashtable -Path $script:manifestPath).FileList) {
            $path = Join-Path -Path $script:sandboxBuildDir -ChildPath $relativePath
            Test-Path -LiteralPath $path -PathType Leaf | Should -BeTrue -Because "$relativePath is required by the manifest"
        }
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

        $sandboxTestPath = Join-Path $script:sandboxBuildDir 'tests/powershell/PSAwake.Fixture.Tests.ps1'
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
        Should -Invoke -CommandName Invoke-Pester -Times 1 -Exactly -Scope It -ParameterFilter {
            $Configuration.Run.Path.Value.Count -eq 1 -and $Configuration.Run.Path.Value[0] -eq $sandboxTestPath
        }
        Test-Path -LiteralPath (Join-Path $script:sandboxBuildDir 'dist\Install-PSAwake.ps1') | Should -BeTrue
        Should -Invoke -CommandName Invoke-Pester -Times 1 -Exactly -Scope It
    }

    It 'Fails a read-only format check without changing fixture bytes' {
        $testPath = Join-Path -Path $script:sandboxBuildDir -ChildPath 'tests/powershell/PSAwake.Fixture.Tests.ps1'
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
    TestTargets = @('tests/powershell/PSAwake.Fixture.Tests.ps1')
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
        Set-Content -LiteralPath (Join-Path -Path $reportRoot -ChildPath 'tests/powershell/PSAwake.Fixture.Tests.ps1') -Value $fixtureTest -Encoding UTF8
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

    It 'Stops before Pester if an explicitly selected suite is missing' {
        $workspace = Join-Path -Path $TestDrive -ChildPath 'MissingTestTarget'
        $null = New-Item -Path $workspace -ItemType Directory
        Copy-Item -LiteralPath (Join-Path -Path $script:sandboxBuildDir -ChildPath 'PSAwake.BuildSettings.psd1') -Destination $workspace
        Mock -CommandName Invoke-Pester { throw 'Pester must not run.' }

        {
            & $script:invokeBuildPath -WorkspacePath $workspace -SkipStatic -SkipPackage -Verbosity None
        } | Should -Throw '*Missing Pester test target: tests/powershell/PSAwake.Fixture.Tests.ps1*'
        Should -Invoke -CommandName Invoke-Pester -Times 0 -Exactly -Scope It
    }

    It 'Returns a null build version when a skip-static workspace has no manifest' {
        $workspace = Join-Path -Path $TestDrive -ChildPath 'ManifestlessBuild'
        $null = New-Item -Path $workspace -ItemType Directory
        Copy-Item -LiteralPath (Join-Path -Path $script:sandboxBuildDir -ChildPath 'PSAwake.BuildSettings.psd1') -Destination $workspace
        $null = New-Item -Path (Join-Path -Path $workspace -ChildPath 'tests/powershell') -ItemType Directory -Force
        Set-Content -LiteralPath (Join-Path -Path $workspace -ChildPath 'tests/powershell/PSAwake.Fixture.Tests.ps1') -Value '# Sandbox test path fixture' -Encoding UTF8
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

Describe 'Exact-installer acceptance runner' -Skip:($env:OS -ne 'Windows_NT') {
    BeforeAll {
        $script:acceptanceRunner = Join-Path -Path $script:repoRoot -ChildPath 'tools/Test-PSAwakeInstallerAcceptance.ps1'
        $script:acceptanceInstaller = Join-Path -Path $TestDrive -ChildPath 'Install-PSAwake.ps1'
        $script:acceptanceReport = Join-Path -Path $TestDrive -ChildPath 'installer-acceptance.xml'
        [System.IO.File]::WriteAllText($script:acceptanceInstaller, "throw 'The fake installer must not run.'")
    }

    It 'Passes through the acceptance result and configures an NUnit report' {
        Mock -CommandName Invoke-Pester {
            [PSCustomObject]@{ Result = 'Passed'; PassedCount = 16; TotalCount = 16; SkippedCount = 0 }
        }

        $result = & $script:acceptanceRunner -InstallerPath $script:acceptanceInstaller -Version 1.0.0 -ReportPath $script:acceptanceReport
        $result.PassedCount | Should -Be 16
        Should -Invoke -CommandName Invoke-Pester -Times 1 -Exactly -Scope It -ParameterFilter {
            $Configuration.TestResult.Enabled.Value -and $Configuration.TestResult.OutputFormat.Value -eq 'NUnitXml' -and
            $Configuration.TestResult.OutputPath.Value -eq $script:acceptanceReport
        }
    }

    It 'Rejects partial discovery even when all discovered cases pass' {
        Mock -CommandName Invoke-Pester {
            [PSCustomObject]@{ Result = 'Passed'; PassedCount = 15; TotalCount = 15; SkippedCount = 0 }
        }

        { & $script:acceptanceRunner -InstallerPath $script:acceptanceInstaller -Version 1.0.0 -ReportPath $script:acceptanceReport } |
            Should -Throw '*15/15 passed*'
    }

    It 'Rejects a skip even when Pester reports a successful run' {
        Mock -CommandName Invoke-Pester {
            [PSCustomObject]@{ Result = 'Passed'; PassedCount = 15; TotalCount = 16; SkippedCount = 1 }
        }

        { & $script:acceptanceRunner -InstallerPath $script:acceptanceInstaller -Version 1.0.0 -ReportPath $script:acceptanceReport } |
            Should -Throw '*15/16 passed*'
    }
}
