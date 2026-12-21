#Requires -Version 5.1
<#
.SYNOPSIS
    Executes PSAwake local formatting, static analysis, Pester testing, and packaging gates.

.DESCRIPTION
    Optionally normalizes encodings (-FixEncoding) and auto-formats PowerShell indentation
    (-Format) via Invoke-Formatter, then runs Gate 1 (Manifest & XML validation), Gate 2
    (PSScriptAnalyzer strict lint), Gate 3 (Pester 5+/6+ suite), and Gate 4 (offline installer).

.PARAMETER Format
    Auto-formats indentation and trailing whitespace across repository PowerShell files
    using PSScriptAnalyzerSettings.psd1 before running validation gates.

.PARAMETER FixEncoding
    Normalizes repository file encodings to match .editorconfig and .gitattributes
    (UTF-8 without BOM + CRLF for PowerShell/XML; UTF-8 without BOM + LF for YAML/Docs/Dotfiles).

.PARAMETER SkipTests
    Skips Gate 3 (Pester test execution) for fast static verification or recursion-safe testing.

.PARAMETER SkipPackage
    Runs Gates 1-3 without compiling dist\Install-PSAwake.ps1.

.PARAMETER Coverage
    Enables Pester code coverage analysis across module and build scripts, outputting
    coverage-local.xml in JaCoCo format.

.PARAMETER MinCoverage
    Minimum required code coverage percentage (0-100) enforced when -Coverage is specified.
    Defaults to 85.

.PARAMETER ShowMissed
    Displays a table of uncovered commands (File, Function, Line, Command) when -Coverage is used.

.PARAMETER Verbosity
    Pester output verbosity level: 'None', 'Normal', 'Detailed', or 'Diagnostic'.

.PARAMETER WorkspacePath
    Repository workspace root path to validate and build. Defaults to the script directory.

.PARAMETER PassThru
    Emits a structured PSAwake.BuildResult object to the pipeline.

.EXAMPLE
    .\Invoke-Build.ps1 -Format
    Auto-fixes indentation and runs all four verification gates.

.EXAMPLE
    .\Invoke-Build.ps1 -Coverage -ShowMissed -Verbosity Normal
    Runs all gates, enforces >= 85% code coverage, and lists any missed commands.

.LINK
    https://github.com/mamanakis/PS-Tools/blob/main/docs/governance/coding-standards.md

.LINK
    https://github.com/mamanakis/PS-Tools/blob/main/docs/governance/release-process.md
#>
[CmdletBinding()]
[OutputType([pscustomobject])]
param (
    [Parameter()]
    [switch]$Format,

    [Parameter()]
    [switch]$FixEncoding,

    [Parameter()]
    [switch]$SkipTests,

    [Parameter()]
    [switch]$SkipPackage,

    [Parameter()]
    [switch]$Coverage,

    [Parameter()]
    [ValidateRange(0, 100)]
    [int]$MinCoverage = 85,

    [Parameter()]
    [switch]$ShowMissed,

    [Parameter()]
    [ValidateSet('None', 'Normal', 'Detailed', 'Diagnostic')]
    [string]$Verbosity = 'Detailed',

    [Parameter()]
    [string]$WorkspacePath,

    [Parameter()]
    [switch]$PassThru
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Write-GateBanner {
    [CmdletBinding()]
    [OutputType([void])]
    param (
        [Parameter(Mandatory = $true)]
        [string]$Text
    )
    Write-Information -MessageData "`n=== $Text ===" -Tags 'Build' -InformationAction Continue
}

$targetWorkspace = if (-not [string]::IsNullOrWhiteSpace($WorkspacePath)) {
    $WorkspacePath
}
elseif (-not [string]::IsNullOrWhiteSpace($PSScriptRoot)) {
    $PSScriptRoot
}
else {
    (Get-Location).ProviderPath
}

$repoRoot     = (Resolve-Path -LiteralPath $targetWorkspace).ProviderPath
$settingsPath = Join-Path $repoRoot 'PSScriptAnalyzerSettings.psd1'
$totalTimer   = [System.Diagnostics.Stopwatch]::StartNew()
$gateResults  = [System.Collections.Generic.List[pscustomobject]]::new()
$stepTimer    = [System.Diagnostics.Stopwatch]::new()

$scriptTargets = @(
    'PSAwake.psm1',
    'PSAwake.psd1',
    'PSAwake.ps1',
    'Export-AwakeAgentSkills.ps1',
    'PSAwake.Tests.ps1',
    'PSScriptAnalyzerSettings.psd1',
    'Build-PSAwakeInstaller.ps1',
    'Install-PSAwakeVerified.ps1',
    'Invoke-Build.ps1'
)

# Optional Pre-Gate A: Normalize file encodings to match .editorconfig / .gitattributes
if ($FixEncoding) {
    Write-GateBanner -Text 'Pre-Gate: Normalizing File Encodings'
    $utf8NoBom = [System.Text.UTF8Encoding]::new($false)

    $crlfFiles = Get-ChildItem -Path $repoRoot -File |
        Where-Object { $_.Extension -in @('.ps1', '.psm1', '.psd1', '.ps1xml') }

    foreach ($file in $crlfFiles) {
        $raw  = [System.IO.File]::ReadAllText($file.FullName)
        $norm = ($raw -replace "\r?\n", "`r`n").TrimEnd() + "`r`n"
        [System.IO.File]::WriteAllText($file.FullName, $norm, $utf8NoBom)
    }

    $lfTargets = @(
        '.gitattributes',
        '.gitignore',
        '.editorconfig',
        'LICENSE',
        'README.md',
        'CHANGELOG.md',
        'CODE_OF_CONDUCT.md',
        'CONTRIBUTING.md',
        'SECURITY.md',
        'SUPPORT.md',
        '.github\pull_request_template.md',
        '.github\ISSUE_TEMPLATE\bug_report.md',
        '.github\ISSUE_TEMPLATE\feature_request.md',
        '.github\ISSUE_TEMPLATE\config.yml',
        '.github\workflows\ci.yml',
        '.github\workflows\release.yml'
    )
    foreach ($rel in $lfTargets) {
        $full = Join-Path $repoRoot $rel
        if (Test-Path -LiteralPath $full -PathType Leaf) {
            $raw  = [System.IO.File]::ReadAllText($full)
            $norm = ($raw -replace "\r?\n", "`n").TrimEnd() + "`n"
            [System.IO.File]::WriteAllText($full, $norm, $utf8NoBom)
        }
    }

    $lfTreeSpecs = @(
        @{ Path = (Join-Path -Path $repoRoot -ChildPath 'docs'); Filter = '*.md' },
        @{ Path = (Join-Path -Path $repoRoot -ChildPath 'en-US'); Filter = '*.help.txt' }
    )
    foreach ($spec in $lfTreeSpecs) {
        if (Test-Path -LiteralPath $spec.Path -PathType Container) {
            $treeFiles = Get-ChildItem -LiteralPath $spec.Path -Filter $spec.Filter -File -Recurse
            foreach ($docFile in $treeFiles) {
                $raw  = [System.IO.File]::ReadAllText($docFile.FullName)
                $norm = ($raw -replace "\r?\n", "`n").TrimEnd() + "`n"
                [System.IO.File]::WriteAllText($docFile.FullName, $norm, $utf8NoBom)
            }
        }
    }
    Write-Information -MessageData 'Normalized CRLF (PS/XML) and LF (YAML/Docs/Config) UTF-8 files.' -Tags 'Build' -InformationAction Continue
}

# Ensure PSScriptAnalyzer is loaded before -Format and Gate 2
if (-not (Get-Module -Name PSScriptAnalyzer -ListAvailable)) {
    throw 'PSScriptAnalyzer is not installed. Run: Install-Module PSScriptAnalyzer -Scope CurrentUser -Force'
}
if (-not (Get-Module -Name PSScriptAnalyzer)) {
    Import-Module -Name PSScriptAnalyzer
}

# Optional Pre-Gate B: Auto-format indentation & trailing whitespace via Invoke-Formatter
if ($Format) {
    Write-GateBanner -Text 'Pre-Gate: Auto-Formatting PowerShell Indentation'
    $stepTimer.Restart()
    $formattedCount = 0
    $scannedCount   = 0

    foreach ($relFile in $scriptTargets) {
        $fullPath = Join-Path $repoRoot $relFile
        if (-not (Test-Path -LiteralPath $fullPath -PathType Leaf)) {
            continue
        }
        $scannedCount++

        $rawBytes = [System.IO.File]::ReadAllBytes($fullPath)
        $hasBom   = ($rawBytes.Length -ge 3 -and [System.BitConverter]::ToString($rawBytes, 0, 3) -eq 'EF-BB-BF')
        $encoding = [System.Text.UTF8Encoding]::new($hasBom)

        $original  = ([System.IO.File]::ReadAllText($fullPath) -replace "\r?\n", "`r`n").TrimEnd() + "`r`n"
        $formatted = Invoke-Formatter -ScriptDefinition $original -Settings $settingsPath
        $formatted = ($formatted -replace "\r?\n", "`r`n").TrimEnd() + "`r`n"

        if ($formatted -cne $original) {
            [System.IO.File]::WriteAllText($fullPath, $formatted, $encoding)
            $formattedCount++
            Write-Information -MessageData "Auto-formatted $relFile" -Tags 'Build' -InformationAction Continue
        }
    }

    $stepTimer.Stop()
    $fmtDetail = if ($formattedCount -gt 0) { "$formattedCount of $scannedCount files updated" } else { "All $scannedCount files already formatted" }
    $gateResults.Add([PSCustomObject]@{
            Gate     = '0. Invoke-Formatter'
            Status   = 'PASSED'
            Detail   = $fmtDetail
            Duration = $stepTimer.Elapsed.ToString('mm\:ss\.ff')
        })
}

# Gate 1: Module Manifest & XML Schema Validation
Write-GateBanner -Text 'Gate 1/4: Manifest & XML Validation'
$stepTimer.Restart()

$manifestPath = Join-Path $repoRoot 'PSAwake.psd1'
$manifest     = Test-ModuleManifest -Path $manifestPath -ErrorAction Stop

foreach ($xmlName in @('PSAwake.Types.ps1xml', 'PSAwake.Format.ps1xml')) {
    $xmlPath = Join-Path $repoRoot $xmlName
    if (Test-Path -LiteralPath $xmlPath -PathType Leaf) {
        $null = [xml](Get-Content -LiteralPath $xmlPath -Raw -ErrorAction Stop)
    }
}

$stepTimer.Stop()
$gateResults.Add([PSCustomObject]@{
        Gate     = '1. Manifest & XML'
        Status   = 'PASSED'
        Detail   = "$($manifest.Name) v$($manifest.Version)"
        Duration = $stepTimer.Elapsed.ToString('mm\:ss\.ff')
    })

# Gate 2: PSScriptAnalyzer Static Analysis
Write-GateBanner -Text 'Gate 2/4: PSScriptAnalyzer Static Lint'
$stepTimer.Restart()

$lintTargets = @(
    'PSAwake.psm1',
    'PSAwake.psd1',
    'PSAwake.ps1',
    'Export-AwakeAgentSkills.ps1',
    'PSAwake.Tests.ps1',
    'Build-PSAwakeInstaller.ps1',
    'Install-PSAwakeVerified.ps1',
    'Invoke-Build.ps1'
)

$findings     = [System.Collections.Generic.List[object]]::new()
$checkedCount = 0

# Run Invoke-ScriptAnalyzer in an isolated runspace so host debugger/coverage hooks (e.g. Pester 6 on PS 5.1) cannot mutate enumerated state
for ($psaAttempt = 1; $psaAttempt -le 3; $psaAttempt++) {
    $findings.Clear()
    $checkedCount = 0
    $psaRunner = [powershell]::Create()
    try {
        $null = $psaRunner.AddCommand('Import-Module').AddParameter('Name', 'PSScriptAnalyzer').AddParameter('ErrorAction', 'Stop')
        $null = $psaRunner.Invoke()
        if ($psaRunner.HadErrors) {
            throw $psaRunner.Streams.Error[0]
        }

        foreach ($relFile in $lintTargets) {
            $fullFile = Join-Path $repoRoot $relFile
            if (Test-Path -LiteralPath $fullFile -PathType Leaf) {
                $checkedCount++
                $psaRunner.Commands.Clear()
                $psaRunner.Streams.Error.Clear()
                $null = $psaRunner.AddCommand('Invoke-ScriptAnalyzer').AddParameter('Path', $fullFile).AddParameter('Settings', $settingsPath)
                $res = $psaRunner.Invoke()
                if ($psaRunner.HadErrors) {
                    throw $psaRunner.Streams.Error[0]
                }
                foreach ($item in $res) {
                    $findings.Add($item)
                }
            }
        }
        break
    }
    catch {
        if ($psaAttempt -ge 3) {
            throw
        }
        Start-Sleep -Milliseconds 200
    }
    finally {
        $psaRunner.Dispose()
    }
}

$stepTimer.Stop()
if ($findings.Count -gt 0) {
    $findingsText = $findings | Format-Table -Property Severity, RuleName, ScriptName, Line, Message -AutoSize | Out-String
    Write-Information -MessageData $findingsText -Tags 'Build' -InformationAction Continue
    throw "Gate 2 Failed: PSScriptAnalyzer reported $($findings.Count) violation(s). Tip: run '.\Invoke-Build.ps1 -Format' to auto-fix indentation/whitespace."
}

$gateResults.Add([PSCustomObject]@{
        Gate     = '2. PSScriptAnalyzer'
        Status   = 'PASSED'
        Detail   = "0 warnings across $checkedCount files"
        Duration = $stepTimer.Elapsed.ToString('mm\:ss\.ff')
    })

# Gate 3: Pester 5+ / 6+ Unit & Integration Suite
$coveragePercent = $null

if ($SkipTests) {
    Write-GateBanner -Text 'Gate 3/4: Pester Test Suite (Skipped)'
    $gateResults.Add([PSCustomObject]@{
            Gate     = '3. Pester'
            Status   = 'SKIPPED'
            Detail   = 'Skipped via -SkipTests'
            Duration = '00:00.00'
        })
}
else {
    Write-GateBanner -Text 'Gate 3/4: Pester Test Suite'
    $stepTimer.Restart()

    $pesterAvailable = Get-Module -Name Pester -ListAvailable |
        Where-Object { $_.Version -ge [version]'5.0.0' } |
        Sort-Object -Property Version -Descending |
        Select-Object -First 1

    if (-not $pesterAvailable) {
        throw 'Pester 5.0+ is required (only legacy 3.x found). Run: Install-Module Pester -Scope CurrentUser -Force -SkipPublisherCheck'
    }

    $legacyPester = Get-Module -Name Pester | Where-Object { $_.Version -lt [version]'5.0.0' }
    if ($legacyPester) {
        Remove-Module -ModuleInfo $legacyPester -Force -ErrorAction SilentlyContinue
    }
    if (-not (Get-Module -Name Pester | Where-Object { $_.Version -ge [version]'5.0.0' })) {
        Import-Module -Name $pesterAvailable.Path -Force
    }

    $pesterConfig                  = New-PesterConfiguration
    $pesterConfig.Run.Path         = (Join-Path $repoRoot 'PSAwake.Tests.ps1')
    $pesterConfig.Run.PassThru     = $true
    $pesterConfig.Output.Verbosity = $Verbosity

    if ($Coverage) {
        $coveragePaths = @(
            (Join-Path $repoRoot 'PSAwake.psm1'),
            (Join-Path $repoRoot 'Build-PSAwakeInstaller.ps1'),
            (Join-Path $repoRoot 'Invoke-Build.ps1')
        ) | Where-Object { Test-Path -LiteralPath $_ -PathType Leaf }

        $pesterConfig.CodeCoverage.Enabled               = $true
        $pesterConfig.CodeCoverage.Path                  = $coveragePaths
        $pesterConfig.CodeCoverage.CoveragePercentTarget = $MinCoverage
        $pesterConfig.CodeCoverage.OutputFormat          = 'JaCoCo'
        $pesterConfig.CodeCoverage.OutputPath            = (Join-Path $repoRoot 'coverage-local.xml')
    }

    $testResult = Invoke-Pester -Configuration $pesterConfig
    $stepTimer.Stop()

    if ($testResult.FailedCount -gt 0) {
        throw "Gate 3 Failed: $($testResult.FailedCount) of $($testResult.TotalCount) Pester test(s) failed."
    }

    $gate3Detail = "$($testResult.PassedCount)/$($testResult.TotalCount) tests passed"

    if ($Coverage) {
        $cc     = $testResult.CodeCoverage
        $rawCov = if ($null -ne $cc -and $null -ne $cc.PSObject.Properties['CoveragePercent']) {
            [double]$cc.CoveragePercent
        }
        elseif ($null -ne $cc -and $cc.CommandsAnalyzedCount -gt 0) {
            ([double]$cc.CommandsExecutedCount / [double]$cc.CommandsAnalyzedCount) * 100.0
        }
        else {
            0.0
        }

        $covPct          = [math]::Round($rawCov, 1)
        $coveragePercent = $covPct
        $gate3Detail     = "$($testResult.PassedCount)/$($testResult.TotalCount) passed | $covPct% coverage"

        $missedList = if ($null -ne $cc -and $null -ne $cc.PSObject.Properties['CommandsMissed']) {
            $cc.CommandsMissed
        }
        elseif ($null -ne $cc -and $null -ne $cc.PSObject.Properties['MissedCommands']) {
            $cc.MissedCommands
        }
        else {
            $null
        }

        if ($ShowMissed -and $missedList) {
            $missedText = $missedList |
                Format-Table -Property File, Function, Line, Command -AutoSize |
                Out-String
            Write-Information -MessageData $missedText -Tags 'Build' -InformationAction Continue
        }

        if ($covPct -lt $MinCoverage) {
            throw "Gate 3 Failed: Code coverage $covPct% is below target $MinCoverage%."
        }
    }

    $gateResults.Add([PSCustomObject]@{
            Gate     = "3. Pester v$($pesterAvailable.Version)"
            Status   = 'PASSED'
            Detail   = $gate3Detail
            Duration = $stepTimer.Elapsed.ToString('mm\:ss\.ff')
        })
}

# Gate 4: Offline Installer Compilation
if (-not $SkipPackage) {
    Write-GateBanner -Text 'Gate 4/4: Build Offline Installer'
    $stepTimer.Restart()

    $builderPath = Join-Path $repoRoot 'Build-PSAwakeInstaller.ps1'
    $outFile     = Join-Path $repoRoot 'dist\Install-PSAwake.ps1'
    $artifact    = & $builderPath -SourcePath $repoRoot -OutputPath $outFile

    $stepTimer.Stop()
    $sizeKb = [math]::Round(($artifact.Length / 1KB), 1)
    $gateResults.Add([PSCustomObject]@{
            Gate     = '4. Offline Installer'
            Status   = 'PASSED'
            Detail   = "dist\Install-PSAwake.ps1 ($sizeKb KB)"
            Duration = $stepTimer.Elapsed.ToString('mm\:ss\.ff')
        })
}

$totalTimer.Stop()

Write-GateBanner -Text "BUILD SUCCEEDED in $($totalTimer.Elapsed.ToString('mm\:ss\.ff'))"
$tableText = $gateResults | Format-Table -AutoSize | Out-String
Write-Information -MessageData $tableText -Tags 'Build' -InformationAction Continue

if ($PassThru) {
    [PSCustomObject]@{
        PSTypeName      = 'PSAwake.BuildResult'
        Succeeded       = $true
        Version         = $manifest.Version.ToString()
        CoveragePercent = $coveragePercent
        TotalDuration   = $totalTimer.Elapsed
        Gates           = $gateResults.ToArray()
    }
}
