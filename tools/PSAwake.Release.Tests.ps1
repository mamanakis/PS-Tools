#Requires -Version 5.1
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }

# These inputs and fixtures are used across Pester script blocks.
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', 'InstallerPath', Justification = 'Pester container data is read in nested setup and test blocks.')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', 'Version', Justification = 'Pester container data is read in nested setup and test blocks.')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', 'Edition', Justification = 'Pester container data is read in nested setup and test blocks.')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', 'ModuleDirectory', Justification = 'Pester container data is read in nested setup and test blocks.')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseDeclaredVarsMoreThanAssignments', 'versionRoot', Justification = 'Pester shares BeforeEach setup with the It blocks.')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseDeclaredVarsMoreThanAssignments', 'profilePath', Justification = 'Pester shares BeforeEach setup with the It blocks.')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseDeclaredVarsMoreThanAssignments', 'install', Justification = 'Pester shares BeforeEach setup with the It blocks.')]
param (
    [string]$InstallerPath,
    [string]$Version,
    [ValidateSet('Core', 'Desktop')]
    [string]$Edition,
    [string]$ModuleDirectory
)

Describe 'Exact release installer acceptance' {
    BeforeAll {
        $script:releaseMoveItem = Get-Command -Name 'Microsoft.PowerShell.Management\Move-Item' -CommandType Cmdlet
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

    It 'Restores the original version when activation fails after the backup move' {
        & $InstallerPath @install
        $oldFile = Join-Path -Path $versionRoot -ChildPath 'restore.txt'
        [System.IO.File]::WriteAllText($oldFile, 'original installation')
        $manifest = Join-Path -Path $versionRoot -ChildPath 'PSAwake.psd1'
        $before = (Get-FileHash -LiteralPath $manifest -Algorithm SHA256).Hash
        # Pester 6 needs an explicit pass-through for the real backup and restoration moves.
        Mock -CommandName Move-Item -MockWith { & $script:releaseMoveItem @PesterBoundParameters }
        Mock -CommandName Move-Item -ParameterFilter {
            $LiteralPath -match '[\\/]\.staging-'
        } -MockWith { throw 'PSAwake acceptance: simulated activation failure' }

        { & $InstallerPath @install } | Should -Throw '*simulated activation failure*'
        [System.IO.File]::ReadAllText($oldFile) | Should -BeExactly 'original installation'
        (Get-FileHash -LiteralPath $manifest -Algorithm SHA256).Hash | Should -BeExactly $before
        @(Get-ChildItem -LiteralPath $moduleRoot -Force | Where-Object { $_.Name -match '^\.(staging|backup)-' }).Count | Should -Be 0
    }

    It 'Preserves user profile content and removes only the managed badge on uninstall' {
        $null = [System.IO.Directory]::CreateDirectory($editionPath)
        $original = "# User Profile`r`n`$env:PSAWAKE_USER_SAMPLE = 'keep'`r`n"
        [System.IO.File]::WriteAllText($profilePath, $original)
        $before = (Get-FileHash -LiteralPath $profilePath -Algorithm SHA256).Hash
        & $InstallerPath @install -WhatIf -AddPromptBadge
        (Get-FileHash -LiteralPath $profilePath -Algorithm SHA256).Hash | Should -BeExactly $before
        & $InstallerPath @install
        (Get-FileHash -LiteralPath $profilePath -Algorithm SHA256).Hash | Should -BeExactly $before
        & $InstallerPath @install -AddPromptBadge
        & $InstallerPath @install -AddPromptBadge
        $profileText = [System.IO.File]::ReadAllText($profilePath)
        $profileText.StartsWith($original) | Should -BeTrue
        [regex]::Matches($profileText, '(?m)^# >>> PSAwake Prompt Indicator >>>').Count | Should -Be 1
        & $InstallerPath @install -Uninstall
        [System.IO.File]::ReadAllText($profilePath) | Should -BeExactly $original
        Test-Path -LiteralPath $moduleRoot | Should -BeFalse
    }

    It 'Acquires and restores actual Win32 thread flags without mocks' {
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
}
