#Requires -Version 5.1
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }

<#
.SYNOPSIS
    Exercises the exact generated offline installer in a Pester sandbox on Windows.
.DESCRIPTION
    Run with the pinned Pester version from PSAwake.BuildSettings.psd1. A Pester
    container supplies all four inputs; CI and release each run one per edition.
    Includes real Win32 power requests and installer rollback/profile tests.
.PARAMETER InstallerPath
    Absolute path to the exact generated Install-PSAwake.ps1 under test.
.PARAMETER Version
    Module version embedded in that installer.
.PARAMETER Edition
    Core or Desktop, matching the Windows test session.
.PARAMETER ModuleDirectory
    PowerShell for Core; WindowsPowerShell for Desktop.
.EXAMPLE
    $data = @{ InstallerPath = (Resolve-Path -LiteralPath '.\dist\Install-PSAwake.ps1').Path; Version = (Import-PowerShellDataFile -LiteralPath '.\PSAwake.psd1').ModuleVersion; Edition = 'Core'; ModuleDirectory = 'PowerShell' }
    Invoke-Pester -Container (New-PesterContainer -Path '.\tests\acceptance\PSAwake.Installer.Tests.ps1' -Data $data)
.LINK
    docs/governance/repository-tools.md
#>

# These inputs and fixtures are used across Pester script blocks.
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', 'InstallerPath', Justification = 'Pester container data is read in nested setup and test blocks.')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', 'Version', Justification = 'Pester container data is read in nested setup and test blocks.')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', 'Edition', Justification = 'Pester container data is read in nested setup and test blocks.')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', 'ModuleDirectory', Justification = 'Pester container data is read in nested setup and test blocks.')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseDeclaredVarsMoreThanAssignments', 'versionRoot', Justification = 'Pester shares BeforeEach setup with the It blocks.')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseDeclaredVarsMoreThanAssignments', 'profilePath', Justification = 'Pester shares BeforeEach setup with the It blocks.')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseDeclaredVarsMoreThanAssignments', 'install', Justification = 'Pester shares BeforeEach setup with the It blocks.')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseDeclaredVarsMoreThanAssignments', 'installerWorker', Justification = 'Pester passes the parsed worker from BeforeAll to test blocks.')]
param (
    [string]$InstallerPath,
    [string]$Version,
    [ValidateSet('Core', 'Desktop')]
    [string]$Edition,
    [string]$ModuleDirectory
)

Describe 'Exact release installer acceptance' {
    BeforeAll {
        Set-StrictMode -Version Latest
        # Parse the exact generated installer; inject approval decisions into its private worker.
        $tokens = $null
        $parseErrors = $null
        $ast = [System.Management.Automation.Language.Parser]::ParseFile($InstallerPath, [ref]$tokens, [ref]$parseErrors)
        if ($parseErrors.Count -ne 0) { throw 'The release installer could not be parsed.' }
        $workerAst = $ast.EndBlock.Statements[-1].PipelineElements[0].CommandElements[0]
        $installerWorker = $workerAst.ScriptBlock.GetScriptBlock()
    }

    BeforeEach {
        $documents = Join-Path -Path $TestDrive -ChildPath ([guid]::NewGuid().ToString('N'))
        $editionPath = Join-Path -Path $documents -ChildPath $ModuleDirectory
        $moduleRoot = Join-Path -Path $editionPath -ChildPath 'Modules/PSAwake'
        $versionRoot = Join-Path -Path $moduleRoot -ChildPath $Version
        $profilePath = Join-Path -Path $editionPath -ChildPath 'Microsoft.PowerShell_profile.ps1'
        $install = @{
            Edition       = $Edition
            DocumentsRoot = $documents
            Scope         = 'CurrentUser'
            NoImport      = $true
        }
    }

    It 'Replaces the current version and preserves a side-by-side version' {
        & $InstallerPath @install
        $older = if ($Version -eq '0.0.0') { '0.0.1' } else { '0.0.0' }
        $sideBySide = Join-Path -Path $moduleRoot -ChildPath "$older/keep.txt"
        $oldFile = Join-Path -Path $versionRoot -ChildPath 'old.txt'
        $null = [System.IO.Directory]::CreateDirectory((Split-Path -Path $sideBySide -Parent))
        [System.IO.File]::WriteAllText($sideBySide, 'side-by-side installation')
        [System.IO.File]::WriteAllText($oldFile, 'replaced installation')
        & $InstallerPath @install

        Test-Path -LiteralPath $oldFile | Should -BeFalse
        [System.IO.File]::ReadAllText($sideBySide) | Should -BeExactly 'side-by-side installation'
        Test-Path -LiteralPath (Join-Path -Path $versionRoot -ChildPath 'PSAwake.psd1') -PathType Leaf | Should -BeTrue
        @(Get-ChildItem -LiteralPath $moduleRoot -Force | Where-Object { $_.Name -match '^\.(staging|backup)-' }).Count | Should -Be 0
    }

    # INS-01: FR-09.3
    It 'INS-01 Restores the original version when activation fails after the backup move' {
        & $InstallerPath @install
        $oldFile = Join-Path -Path $versionRoot -ChildPath 'restore.txt'
        [System.IO.File]::WriteAllText($oldFile, 'original installation')
        $manifest = Join-Path -Path $versionRoot -ChildPath 'PSAwake.psd1'
        $before = (Get-FileHash -LiteralPath $manifest -Algorithm SHA256).Hash
        # Pester 6 needs an explicit pass-through for the real backup and restoration moves.
        Mock -CommandName Rename-Item -MockWith {
            $renameCmdlet = Get-Command -Name 'Microsoft.PowerShell.Management\Rename-Item' -CommandType Cmdlet
            & $renameCmdlet @PesterBoundParameters
        }
        Mock -CommandName Rename-Item -ParameterFilter {
            $LiteralPath -match '[\\/]\.staging-'
        } -MockWith { throw 'PSAwake acceptance: simulated activation failure' }

        { & $InstallerPath @install } | Should -Throw '*simulated activation failure*'
        [System.IO.File]::ReadAllText($oldFile) | Should -BeExactly 'original installation'
        (Get-FileHash -LiteralPath $manifest -Algorithm SHA256).Hash | Should -BeExactly $before
        @(Get-ChildItem -LiteralPath $moduleRoot -Force | Where-Object { $_.Name -match '^\.(staging|backup)-' }).Count | Should -Be 0
    }

    # INS-02: FR-09.3
    It 'INS-02 Reports activation and rollback errors and preserves the recovery backup' {
        & $InstallerPath @install
        [System.IO.File]::WriteAllText((Join-Path -Path $versionRoot -ChildPath 'restore.txt'), 'original installation')
        Mock -CommandName Rename-Item -MockWith {
            $renameCmdlet = Get-Command -Name 'Microsoft.PowerShell.Management\Rename-Item' -CommandType Cmdlet
            & $renameCmdlet @PesterBoundParameters
        }
        Mock -CommandName Rename-Item -ParameterFilter {
            $LiteralPath -match '[\\/]\.staging-'
        } -MockWith { throw 'PSAwake acceptance: simulated activation failure' }
        Mock -CommandName Rename-Item -ParameterFilter {
            $LiteralPath -match '[\\/]\.backup-'
        } -MockWith { throw 'PSAwake acceptance: simulated rollback failure' }

        $failure = { & $InstallerPath @install } | Should -Throw '*simulated activation failure*Rollback failed:*simulated rollback failure*' -PassThru
        $backups = @(Get-ChildItem -LiteralPath $moduleRoot -Directory -Force | Where-Object { $_.Name -like '.backup-*' })
        $backups.Count | Should -Be 1
        $failure.Exception.Message | Should -Match ([regex]::Escape($backups[0].FullName))
        $retainedFile = Join-Path -Path $backups[0].FullName -ChildPath 'restore.txt'
        [System.IO.File]::ReadAllText($retainedFile) | Should -BeExactly 'original installation'
        Test-Path -LiteralPath $versionRoot | Should -BeFalse
        @(Get-ChildItem -LiteralPath $moduleRoot -Force | Where-Object { $_.Name -like '.staging-*' }).Count | Should -Be 0
    }

    It 'Uses the current PowerShell location for a relative Documents root' {
        $install.DocumentsRoot = '.\RelativeDocuments'
        $expected = Join-Path -Path $TestDrive -ChildPath "RelativeDocuments/$ModuleDirectory/Modules/PSAwake/$Version/PSAwake.psd1"
        $relativeProfile = Join-Path -Path $TestDrive -ChildPath "RelativeDocuments/$ModuleDirectory/Microsoft.PowerShell_profile.ps1"
        Push-Location -LiteralPath $TestDrive
        try {
            & $InstallerPath @install -AddPromptBadge -WhatIf
            Test-Path -LiteralPath (Join-Path -Path $TestDrive -ChildPath 'RelativeDocuments') | Should -BeFalse
            & $InstallerPath @install -AddPromptBadge
            Test-Path -LiteralPath $expected -PathType Leaf | Should -BeTrue
            Test-Path -LiteralPath $relativeProfile -PathType Leaf | Should -BeTrue
        }
        finally {
            Pop-Location
        }
    }

    It 'Preserves bytes and encoding through preview, badge updates, and uninstall' {
        $null = [System.IO.Directory]::CreateDirectory($editionPath)
        $original = "  # Caf$([char]0x00E9) $([char]0x4E2D)`r`n`$env:PSAWAKE_USER_SAMPLE = 'keep'  "
        $encodings = @(
            [System.Text.UTF8Encoding]::new($false)
            [System.Text.UTF8Encoding]::new($true)
            [System.Text.UnicodeEncoding]::new($false, $true)
        )
        foreach ($encoding in $encodings) {
            [byte[]]$bytes = $encoding.GetPreamble() + $encoding.GetBytes($original)
            $snapshot = [System.Convert]::ToBase64String($bytes)
            [System.IO.File]::WriteAllBytes($profilePath, $bytes)
            & $InstallerPath @install -WhatIf -AddPromptBadge
            [System.Convert]::ToBase64String([System.IO.File]::ReadAllBytes($profilePath)) | Should -BeExactly $snapshot
            & $InstallerPath @install
            [System.Convert]::ToBase64String([System.IO.File]::ReadAllBytes($profilePath)) | Should -BeExactly $snapshot
            & $InstallerPath @install -AddPromptBadge
            $installedBytes = [System.IO.File]::ReadAllBytes($profilePath)
            $unchangedPrefix = [System.Convert]::ToBase64String($installedBytes, 0, $bytes.Length)
            $unchangedPrefix | Should -BeExactly $snapshot
            $backups = @(Get-ChildItem -LiteralPath $editionPath -File -Filter '*.psawake-*.bak' | ForEach-Object {
                    [System.Convert]::ToBase64String([System.IO.File]::ReadAllBytes($_.FullName))
                })
            $backups | Should -Contain $snapshot
            $after = [System.Convert]::ToBase64String($installedBytes)
            & $InstallerPath @install -AddPromptBadge
            [System.Convert]::ToBase64String([System.IO.File]::ReadAllBytes($profilePath)) | Should -BeExactly $after
            $profileText = $encoding.GetString($installedBytes)
            [regex]::Matches($profileText, '(?m)^# >>> PSAwake Prompt Indicator >>>').Count | Should -Be 1
            & $InstallerPath @install -Uninstall
            [System.Convert]::ToBase64String([System.IO.File]::ReadAllBytes($profilePath)) | Should -BeExactly $snapshot
            Test-Path -LiteralPath $moduleRoot | Should -BeFalse
        }
    }

    It 'Leaves unsupported bytes and marker-like here-string content untouched' {
        $null = [System.IO.Directory]::CreateDirectory($editionPath)
        [System.IO.File]::WriteAllBytes($profilePath, [byte[]]@(0x23, 0x20, 0xFF))
        $before = (Get-FileHash -LiteralPath $profilePath -Algorithm SHA256).Hash
        & $InstallerPath @install -AddPromptBadge
        (Get-FileHash -LiteralPath $profilePath -Algorithm SHA256).Hash | Should -BeExactly $before
        $profileText = @'
$example = @"
# >>> PSAwake Prompt Indicator >>>
Not a PSAwake block.
# <<< PSAwake Prompt Indicator <<<
"@
'@
        [System.IO.File]::WriteAllText($profilePath, $profileText)
        & $InstallerPath @install -Uninstall
        [System.IO.File]::ReadAllText($profilePath) | Should -BeExactly $profileText
    }

    # INS-07: FR-09.2
    It 'INS-07 Skips a badge edit if the existing or proposed profile does not parse' {
        $null = [System.IO.Directory]::CreateDirectory((Split-Path -Path $profilePath -Parent))
        [System.IO.File]::WriteAllText($profilePath, 'if ($true) {')
        $before = (Get-FileHash -LiteralPath $profilePath -Algorithm SHA256).Hash
        $warnings = & $InstallerPath @install -AddPromptBadge 3>&1
        ($warnings -join "`n") | Should -Match 'has PowerShell parse errors in this host'
        (Get-FileHash -LiteralPath $profilePath -Algorithm SHA256).Hash | Should -BeExactly $before
        Test-Path -LiteralPath $versionRoot -PathType Container | Should -BeTrue

        # This profile parses before uninstall, but the markers bracket a needed opening brace.
        $marked = @'
# >>> PSAwake Prompt Indicator >>>
if ($true) {
# <<< PSAwake Prompt Indicator <<<
    $setting = 1
}
'@
        [System.IO.File]::WriteAllText($profilePath, $marked)
        $before = (Get-FileHash -LiteralPath $profilePath -Algorithm SHA256).Hash
        $warnings = & $InstallerPath @install -Uninstall 3>&1
        ($warnings -join "`n") | Should -Match 'proposed badge edit would cause PowerShell parse errors'
        (Get-FileHash -LiteralPath $profilePath -Algorithm SHA256).Hash | Should -BeExactly $before
        Test-Path -LiteralPath $versionRoot | Should -BeFalse
        @(Get-ChildItem -LiteralPath (Split-Path -Path $profilePath -Parent) -Filter '*.psawake-*.bak').Count | Should -Be 0
    }

    It 'Does not write or import when installation approval is declined for every edition' {
        $out = @(& $installerWorker -Edition All -Scope CurrentUser -DocumentsRoot $documents -AddPromptBadge:$true -Approve { $false })
        $out.Count | Should -Be 0
        Test-Path -LiteralPath $documents | Should -BeFalse
    }

    It 'Edits and imports only the approved edition when the preferred edition is declined' {
        $otherDir = if ($ModuleDirectory -eq 'PowerShell') { 'WindowsPowerShell' } else { 'PowerShell' }
        $approvedRoot = Join-Path -Path $documents -ChildPath $otherDir
        $prefix = $approvedRoot + [System.IO.Path]::DirectorySeparatorChar
        $approveOther = ({
                param ([string]$Target)
                $Target.StartsWith($prefix, [System.StringComparison]::OrdinalIgnoreCase)
            }).GetNewClosure()
        try {
            $out = & $installerWorker -Edition All -Scope CurrentUser -DocumentsRoot $documents -AddPromptBadge:$true -Approve $approveOther
            $out.PSObject.TypeNames | Should -Contain 'PSAwake.Status'
            Test-Path -LiteralPath $editionPath | Should -BeFalse
            Test-Path -LiteralPath (Join-Path -Path $approvedRoot -ChildPath "Modules/PSAwake/$Version/PSAwake.psd1") | Should -BeTrue
            Test-Path -LiteralPath (Join-Path -Path $approvedRoot -ChildPath 'Microsoft.PowerShell_profile.ps1') | Should -BeTrue
        }
        finally {
            Remove-Module -Name PSAwake -Force -ErrorAction SilentlyContinue
            if (Get-TypeData -TypeName 'PSAwake.Status') {
                Remove-TypeData -TypeName 'PSAwake.Status'
            }
        }
    }

    It 'Leaves the module and profile untouched when uninstall approval is declined' {
        & $InstallerPath @install -AddPromptBadge
        $before = (Get-FileHash -LiteralPath $profilePath -Algorithm SHA256).Hash
        & $installerWorker -Edition $Edition -Scope CurrentUser -DocumentsRoot $documents -Uninstall:$true -Approve { $false }
        Test-Path -LiteralPath $versionRoot -PathType Container | Should -BeTrue
        (Get-FileHash -LiteralPath $profilePath -Algorithm SHA256).Hash | Should -BeExactly $before
    }

    It 'INS-03 Keeps both editions installed after a profile write failure and can retry' {
        $desktop = Join-Path -Path $documents -ChildPath 'WindowsPowerShell'
        $desktopProfile = Join-Path -Path $desktop -ChildPath 'Microsoft.PowerShell_profile.ps1'
        # A directory at the profile filename makes the Desktop file activation fail.
        $null = [System.IO.Directory]::CreateDirectory($desktopProfile)
        $warnings = & $InstallerPath -Edition All -Scope CurrentUser -DocumentsRoot $documents -NoImport -AddPromptBadge 3>&1
        ($warnings -join ' ') | Should -Match 'Profile \[Desktop .*failed'
        foreach ($moduleDir in @('WindowsPowerShell', 'PowerShell')) {
            Test-Path -LiteralPath (Join-Path -Path $documents -ChildPath "$moduleDir/Modules/PSAwake/$Version/PSAwake.psd1") -PathType Leaf | Should -BeTrue
        }
        $coreProfile = Join-Path -Path $documents -ChildPath 'PowerShell/Microsoft.PowerShell_profile.ps1'
        Test-Path -LiteralPath $coreProfile -PathType Leaf | Should -BeTrue
        Remove-Item -LiteralPath $desktopProfile -Force
        & $InstallerPath -Edition All -Scope CurrentUser -DocumentsRoot $documents -NoImport -AddPromptBadge
        Test-Path -LiteralPath $desktopProfile -PathType Leaf | Should -BeTrue
    }

    It 'INS-04 Defers automatic import while the calling thread owns a real wake request' {
        & $InstallerPath @install
        $manifest = Join-Path -Path $versionRoot -ChildPath 'PSAwake.psd1'
        $module = Import-Module -Name $manifest -PassThru -ErrorAction Stop
        $otherDocuments = Join-Path -Path $TestDrive -ChildPath ([guid]::NewGuid().ToString('N'))
        try {
            Invoke-WithAwake -Quiet -ArgumentList @($InstallerPath, $Edition, $otherDocuments, $module.Path) -ScriptBlock {
                param($Installer, $TargetEdition, $TargetDocuments, $OriginalModulePath)
                & $Installer -Edition $TargetEdition -Scope CurrentUser -DocumentsRoot $TargetDocuments
                (Get-AwakeStatus -Quiet) | Should -BeTrue
                (Get-Module -Name PSAwake).Path | Should -BeExactly $OriginalModulePath
            }
            (Get-AwakeStatus -Quiet) | Should -BeFalse
            Test-Path -LiteralPath (Join-Path -Path $otherDocuments -ChildPath "$ModuleDirectory/Modules/PSAwake/$Version/PSAwake.psd1") -PathType Leaf | Should -BeTrue
        }
        finally {
            Remove-Module -ModuleInfo $module -Force
            if (Get-TypeData -TypeName 'PSAwake.Status') {
                Remove-TypeData -TypeName 'PSAwake.Status'
            }
        }
    }

    It 'INS-05 Removes both editions and cleans the other profile when one profile is locked' {
        & $InstallerPath -Edition All -Scope CurrentUser -DocumentsRoot $documents -NoImport -AddPromptBadge
        $desktopProfile = Join-Path -Path $documents -ChildPath 'WindowsPowerShell/Microsoft.PowerShell_profile.ps1'
        $coreProfile = Join-Path -Path $documents -ChildPath 'PowerShell/Microsoft.PowerShell_profile.ps1'
        $before = (Get-FileHash -LiteralPath $desktopProfile -Algorithm SHA256).Hash
        [System.IO.File]::ReadAllText($coreProfile) | Should -Match 'PSAwake Prompt Indicator'

        # Allow reads but deny the delete sharing needed to replace the profile.
        $profileLock = [System.IO.File]::Open($desktopProfile, [System.IO.FileMode]::Open,
            [System.IO.FileAccess]::Read, [System.IO.FileShare]::Read)
        try {
            $warnings = & $InstallerPath -Edition All -Scope CurrentUser -DocumentsRoot $documents -Uninstall 3>&1
        }
        finally {
            $profileLock.Dispose()
        }

        ($warnings -join ' ') | Should -Match 'Profile cleanup \[Desktop .*failed:'
        foreach ($moduleDir in @('WindowsPowerShell', 'PowerShell')) {
            Test-Path -LiteralPath (Join-Path -Path $documents -ChildPath "$moduleDir/Modules/PSAwake") | Should -BeFalse
        }
        (Get-FileHash -LiteralPath $desktopProfile -Algorithm SHA256).Hash | Should -BeExactly $before
        [System.IO.File]::ReadAllText($coreProfile) | Should -Not -Match 'PSAwake Prompt Indicator'

        # A retry can clean the remaining profile after the modules are already gone.
        & $InstallerPath -Edition All -Scope CurrentUser -DocumentsRoot $documents -Uninstall
        [System.IO.File]::ReadAllText($desktopProfile) | Should -Not -Match 'PSAwake Prompt Indicator'
    }

    It 'INS-06 Defers uninstall while the calling thread owns a real wake request, then allows retry' {
        & $InstallerPath @install -AddPromptBadge
        $manifest = Join-Path -Path $versionRoot -ChildPath 'PSAwake.psd1'
        $module = Import-Module -Name $manifest -PassThru -ErrorAction Stop
        try {
            $profileHash = (Get-FileHash -LiteralPath $profilePath -Algorithm SHA256).Hash
            $warnings = Invoke-WithAwake -Quiet -ErrorAction Stop -ArgumentList @($InstallerPath, $Edition, $documents) -ScriptBlock {
                param($Installer, $TargetEdition, $TargetDocuments)
                & $Installer -Edition $TargetEdition -Scope CurrentUser -DocumentsRoot $TargetDocuments -Uninstall 3>&1
                (Get-AwakeStatus -Quiet) | Should -BeTrue
            }
            ($warnings -join ' ') | Should -Match 'Uninstall deferred'
            (Get-Module -Name PSAwake).Path | Should -BeExactly $module.Path
            Test-Path -LiteralPath $versionRoot -PathType Container | Should -BeTrue
            (Get-FileHash -LiteralPath $profilePath -Algorithm SHA256).Hash | Should -BeExactly $profileHash
            (Get-AwakeStatus -Quiet) | Should -BeFalse

            & $InstallerPath @install -Uninstall
            Test-Path -LiteralPath $moduleRoot | Should -BeFalse
            Get-Module -Name PSAwake | Should -BeNullOrEmpty
            [System.IO.File]::ReadAllText($profilePath) | Should -Not -Match 'PSAwake Prompt Indicator'
        }
        finally {
            $remainingModule = Get-Module -Name PSAwake | Where-Object -Property Path -EQ $module.Path
            if ($remainingModule) { Remove-Module -ModuleInfo $remainingModule -Force }
            if (Get-TypeData -TypeName 'PSAwake.Status') {
                Remove-TypeData -TypeName 'PSAwake.Status'
            }
        }
    }

    # WIN-01: FR-02.4, FR-06.7 (unadjusted timeout only)
    It 'WIN-01 Acquires and restores actual Win32 thread flags without mocks' {
        & $InstallerPath @install
        $manifest = Join-Path -Path $versionRoot -ChildPath 'PSAwake.psd1'
        $module = Import-Module -Name $manifest -PassThru -ErrorAction Stop
        try {
            # The runner starts a clean PowerShell process for this test step. The probes
            # request the expected state and inspect the actual prior state on this thread.
            & $module {
                Initialize-AwakeInterop
                $continuous = [uint32]2147483648
                $system = [uint32]2147483649
                $systemAndDisplay = [uint32]2147483651
                $prior = Invoke-Win32SetExecutionState -RawFlags $system
                if ($prior -eq 0) { throw 'Could not seed real Win32 execution state.' }
                try {
                    $during = Invoke-WithAwake -Name 'Release native smoke' -Quiet -DisplayOn -ScriptBlock {
                        Invoke-Win32SetExecutionState -RawFlags $systemAndDisplay
                    }
                    if ($during -ne $systemAndDisplay) { throw "Unexpected Win32 flags during acquisition: $during" }
                    $after = Invoke-Win32SetExecutionState -RawFlags $system
                    if ($after -ne $system) { throw "Expected the previous system-only state, got: $after" }

                    $timer = [System.Diagnostics.Stopwatch]::StartNew()
                    Start-Awake -Seconds 1 -DisplayOn -Quiet -NoProgress -ErrorAction Stop
                    if ($timer.Elapsed.TotalMilliseconds -lt 900) { throw 'Start-Awake expired prematurely.' }
                    if (Get-AwakeStatus -Quiet) { throw 'Start-Awake left an active or pending status after timing out.' }
                    $afterTimeout = Invoke-Win32SetExecutionState -RawFlags $system
                    if ($afterTimeout -ne $system) { throw "Timed Start-Awake did not restore the seeded system-only state: $afterTimeout" }
                }
                finally {
                    $restored = Invoke-Win32SetExecutionState -RawFlags ($prior -bor $continuous)
                    if ($restored -eq 0) { throw 'Could not restore the original Win32 execution state.' }
                }
            }
        }
        finally {
            Remove-Module -ModuleInfo $module -Force
            if (Get-TypeData -TypeName 'PSAwake.Status') {
                Remove-TypeData -TypeName 'PSAwake.Status'
            }
        }
    }

    # WIN-02: FR-02.1, FR-02.3
    It 'WIN-02 Keeps a native wake request until a disposable child exits and restores prior flags' {
        & $InstallerPath @install
        $manifest = Join-Path -Path $versionRoot -ChildPath 'PSAwake.psd1'
        $eventName = 'PSAwake.Acceptance.' + [guid]::NewGuid().ToString('N')
        $exitSignal = [System.Threading.EventWaitHandle]::new($false, [System.Threading.EventResetMode]::ManualReset, $eventName)
        $module = $null
        $fixtureProcess = $null
        try {
            $module = Import-Module -Name $manifest -PassThru -ErrorAction Stop
            $fixtureCommand = @'
$signal = [System.Threading.EventWaitHandle]::OpenExisting('__EVENT_NAME__')
try {
    if (-not $signal.WaitOne(30000)) { exit 17 }
    Start-Sleep -Milliseconds 500
}
finally { $signal.Dispose() }
exit 0
'@
            $fixtureCommand = $fixtureCommand.Replace('__EVENT_NAME__', $eventName)
            $encoded = [System.Convert]::ToBase64String([System.Text.Encoding]::Unicode.GetBytes($fixtureCommand))
            $engineName = if ($PSVersionTable.PSEdition -eq 'Desktop') { 'powershell.exe' } else { 'pwsh.exe' }
            $engine = Join-Path -Path $PSHOME -ChildPath $engineName
            $fixtureProcess = Start-Process -FilePath $engine -ArgumentList @('-NoLogo', '-NoProfile', '-NonInteractive', '-EncodedCommand', $encoded) -PassThru

            & $module {
                param($Child, $Signal)
                Initialize-AwakeInterop
                $continuous = [uint32]2147483648
                $system = [uint32]2147483649
                $systemAndDisplay = [uint32]2147483651
                $prior = Invoke-Win32SetExecutionState -RawFlags $system
                if ($prior -eq 0) { throw 'Could not seed real Win32 execution state.' }
                try {
                    # Release the child only after Start-Awake has acquired the native request.
                    Start-Awake -ProcessId $Child.Id -DisplayOn -NoProgress -InformationAction Continue -ErrorAction Stop 6>&1 |
                        ForEach-Object -Process {
                            if ($_ -is [System.Management.Automation.InformationRecord] -and
                                ([string]$_.MessageData).StartsWith('Awake [', [System.StringComparison]::Ordinal)) {
                                if ($Child.HasExited -or -not (Get-AwakeStatus -Quiet)) {
                                    throw 'Expected a live process and an active wake request before signaling exit.'
                                }
                                $during = Invoke-Win32SetExecutionState -RawFlags $systemAndDisplay
                                if ($during -ne $systemAndDisplay) { throw "Unexpected Win32 flags while the child was live: $during" }
                                [void]$Signal.Set()
                            }
                        }
                    if (-not $Child.HasExited -or $Child.ExitCode -ne 0) {
                        throw 'Process binding returned before the child exited normally in response to the signal.'
                    }
                    if (Get-AwakeStatus -Quiet) { throw 'Process binding left an active or pending wake request.' }
                    $after = Invoke-Win32SetExecutionState -RawFlags $system
                    if ($after -ne $system) { throw "Process binding did not restore the seeded system-only state: $after" }
                }
                finally {
                    $restored = Invoke-Win32SetExecutionState -RawFlags ($prior -bor $continuous)
                    if ($restored -eq 0) { throw 'Could not restore the original Win32 execution state.' }
                }
            } $fixtureProcess $exitSignal
        }
        finally {
            [void]$exitSignal.Set()
            try {
                if ($null -ne $fixtureProcess) {
                    try {
                        if (-not $fixtureProcess.WaitForExit(2000)) { $fixtureProcess.Kill() }
                    }
                    finally { $fixtureProcess.Dispose() }
                }
            }
            finally {
                $exitSignal.Dispose()
                if ($null -ne $module) {
                    Remove-Module -ModuleInfo $module -Force
                    if (Get-TypeData -TypeName 'PSAwake.Status') {
                        Remove-TypeData -TypeName 'PSAwake.Status'
                    }
                }
            }
        }
    }
}
