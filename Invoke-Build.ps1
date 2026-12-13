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

.PARAMETER SkipPackage
    Runs Gates 1-3 without compiling dist\Install-PSAwake.ps1.

.PARAMETER Verbosity
    Pester output verbosity level: 'None', 'Normal', 'Detailed', or 'Diagnostic'.

.PARAMETER PassThru
    Emits a structured PSAwake.BuildResult object to the pipeline.

.EXAMPLE
    .\Invoke-Build.ps1 -Format
    Auto-fixes indentation (such as PSAwake.psd1) and runs all four verification gates.

.EXAMPLE
    .\Invoke-Build.ps1 -Format -SkipPackage -Verbosity Normal
    Fast pre-commit check: formats PowerShell files, lints, and runs Pester concisely.
#>
[CmdletBinding()]
[OutputType([pscustomobject])]
param (
    [Parameter()]
    [switch]$Format,

    [Parameter()]
    [switch]$FixEncoding,

    [Parameter()]
    [switch]$SkipPackage,

    [Parameter()]
    [ValidateSet('None', 'Normal', 'Detailed', 'Diagnostic')]
    [string]$Verbosity = 'Detailed',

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

$repoRoot     = $PSScriptRoot
$settingsPath = Join-Path $repoRoot 'PSScriptAnalyzerSettings.psd1'
$totalTimer   = [System.Diagnostics.Stopwatch]::StartNew()
$gateResults  = [System.Collections.Generic.List[pscustomobject]]::new()
$stepTimer    = [System.Diagnostics.Stopwatch]::new()

$scriptTargets = @(
    'PSAwake.psm1',
    'PSAwake.psd1',
    'PSAwake.Tests.ps1',
    'PSScriptAnalyzerSettings.psd1',
    'Build-PSAwakeInstaller.ps1',
    'Invoke-Build.ps1'
)

# Optional Pre-Gate A: Normalize file encodings to match .editorconfig / .gitattributes
if ($FixEncoding) {
    Write-GateBanner -Text 'Pre-Gate: Normalizing File Encodings'
    $utf8NoBom = [System.Text.UTF8Encoding]::new($false)

    $crlfFiles = Get-ChildItem -Path $repoRoot -File |
        Where-Object { $_.Extension -in @('.ps1', '.psm1', '.psd1', '.ps1xml') }

    foreach ($file in $crlfFiles) {
        $raw  = Get-Content -LiteralPath $file.FullName -Raw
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
        '.github\workflows\ci.yml',
        '.github\workflows\release.yml'
    )
    foreach ($rel in $lfTargets) {
        $full = Join-Path $repoRoot $rel
        if (Test-Path -LiteralPath $full -PathType Leaf) {
            $raw  = Get-Content -LiteralPath $full -Raw
            $norm = ($raw -replace "\r?\n", "`n").TrimEnd() + "`n"
            [System.IO.File]::WriteAllText($full, $norm, $utf8NoBom)
        }
    }
    Write-Information -MessageData 'Normalized CRLF (PS/XML) and LF (YAML/Docs/Config) UTF-8 files.' -Tags 'Build' -InformationAction Continue
}

# Ensure PSScriptAnalyzer is loaded before -Format and Gate 2
if (-not (Get-Module -Name PSScriptAnalyzer -ListAvailable)) {
    throw 'PSScriptAnalyzer is not installed. Run: Install-Module PSScriptAnalyzer -Scope CurrentUser -Force'
}
Import-Module -Name PSScriptAnalyzer -Force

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

        $original  = ((Get-Content -LiteralPath $fullPath -Raw) -replace "\r?\n", "`r`n").TrimEnd() + "`r`n"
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
    'PSAwake.Tests.ps1',
    'Build-PSAwakeInstaller.ps1',
    'Invoke-Build.ps1'
)

$findings     = [System.Collections.Generic.List[object]]::new()
$checkedCount = 0

foreach ($relFile in $lintTargets) {
    $fullFile = Join-Path $repoRoot $relFile
    if (Test-Path -LiteralPath $fullFile -PathType Leaf) {
        $checkedCount++
        $res = Invoke-ScriptAnalyzer -Path $fullFile -Settings $settingsPath
        foreach ($item in $res) {
            $findings.Add($item)
        }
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
Write-GateBanner -Text 'Gate 3/4: Pester Test Suite'
$stepTimer.Restart()

$pesterAvailable = Get-Module -Name Pester -ListAvailable |
    Where-Object { $_.Version -ge [version]'5.0.0' } |
    Sort-Object -Property Version -Descending |
    Select-Object -First 1

if (-not $pesterAvailable) {
    throw 'Pester 5.0+ is required (only legacy 3.x found). Run: Install-Module Pester -Scope CurrentUser -Force -SkipPublisherCheck'
}

Remove-Module -Name Pester -Force -ErrorAction SilentlyContinue
Import-Module -Name $pesterAvailable.Path -Force

$pesterConfig                  = New-PesterConfiguration
$pesterConfig.Run.Path         = (Join-Path $repoRoot 'PSAwake.Tests.ps1')
$pesterConfig.Run.PassThru     = $true
$pesterConfig.Output.Verbosity = $Verbosity

$testResult = Invoke-Pester -Configuration $pesterConfig
$stepTimer.Stop()

if ($testResult.FailedCount -gt 0) {
    throw "Gate 3 Failed: $($testResult.FailedCount) of $($testResult.TotalCount) Pester test(s) failed."
}

$gateResults.Add([PSCustomObject]@{
        Gate     = "3. Pester v$($pesterAvailable.Version)"
        Status   = 'PASSED'
        Detail   = "$($testResult.PassedCount)/$($testResult.TotalCount) tests passed"
        Duration = $stepTimer.Elapsed.ToString('mm\:ss\.ff')
    })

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
        PSTypeName    = 'PSAwake.BuildResult'
        Succeeded     = $true
        Version       = $manifest.Version.ToString()
        TotalDuration = $totalTimer.Elapsed
        Gates         = $gateResults.ToArray()
    }
}
