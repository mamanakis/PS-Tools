#Requires -Version 5.1
<#
.SYNOPSIS
    Executes PSAwake local formatting, static analysis, Pester testing, and packaging gates.

.DESCRIPTION
    Optionally normalizes encodings (-FixEncoding) and auto-formats PowerShell indentation
    (-Format) via Invoke-Formatter, then runs Gate 1 (Manifest & XML validation), Gate 2
    (PSScriptAnalyzer strict lint), Gate 3 (pinned Pester suite), and Gate 4 (offline installer).

.PARAMETER Format
    Auto-formats indentation and trailing whitespace across repository PowerShell files
    using PSScriptAnalyzerSettings.psd1 before running validation gates.

.PARAMETER CheckFormat
    Checks the same formatting as -Format without editing files. Used by CI and release.

.PARAMETER SkipStatic
    Skips manifest, XML, and analyzer gates when they already passed for this commit.
    Cannot be combined with -Format, -CheckFormat, or -FixEncoding.

.PARAMETER InstallTools
    Installs missing pinned build tools from PSGallery for the current user.

.PARAMETER ReportTag
    Writes test-results-<tag>.xml and, with -Coverage, coverage-<tag>.xml to the workspace.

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
    Defaults to the shared floor in PSAwake.BuildSettings.psd1.

.PARAMETER ShowMissed
    Displays a table of uncovered commands (File, Function, Line, Command) when -Coverage is used.

.PARAMETER Verbosity
    Pester output verbosity level: 'None', 'Normal', 'Detailed', or 'Diagnostic'.

.PARAMETER WorkspacePath
    Repository workspace root path to validate and build. Defaults to the script directory.

.PARAMETER PassThru
    Emits a structured PSAwake.BuildResult object to the pipeline. With -SkipStatic,
    reads Version from the manifest as data if available, without validating the module.

.EXAMPLE
    .\Invoke-Build.ps1 -Format
    Auto-fixes indentation and runs all four verification gates.

.EXAMPLE
    .\Invoke-Build.ps1 -Coverage -ShowMissed -Verbosity Normal
    Runs all gates, enforces the shared coverage floor, and lists any missed commands.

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
    [switch]$CheckFormat,

    [Parameter()]
    [switch]$SkipStatic,

    [Parameter()]
    [switch]$InstallTools,

    [Parameter()]
    [ValidatePattern('\A[A-Za-z0-9][A-Za-z0-9-]*\z')]
    [string]$ReportTag,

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
    [int]$MinCoverage,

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
$manifestPath = Join-Path -Path $repoRoot -ChildPath 'PSAwake.psd1'
$settingsPath = Join-Path $repoRoot 'PSScriptAnalyzerSettings.psd1'
$totalTimer   = [System.Diagnostics.Stopwatch]::StartNew()
$gateResults  = [System.Collections.Generic.List[pscustomobject]]::new()
$stepTimer    = [System.Diagnostics.Stopwatch]::new()

$policy = Import-PowerShellDataFile -LiteralPath (Join-Path -Path $repoRoot -ChildPath 'PSAwake.BuildSettings.psd1')
$scriptTargets = @($policy.Targets)
if (-not $PSBoundParameters.ContainsKey('MinCoverage')) { $MinCoverage = $policy.MinCoverage }
if (($Format -and $CheckFormat) -or ($SkipStatic -and ($Format -or $CheckFormat -or $FixEncoding))) {
    throw 'Choose either Format or CheckFormat, and do not combine formatting or encoding checks with SkipStatic.'
}
if ($SkipStatic -and $SkipTests -and $SkipPackage) { throw 'At least one build gate must run.' }

function Get-PinnedBuildModule {
    [CmdletBinding()]
    [OutputType([System.Management.Automation.PSModuleInfo])]
    param (
        [Parameter(Mandatory = $true)]
        [string]$Name,

        [Parameter(Mandatory = $true)]
        [version]$Version,

        [Parameter()]
        [switch]$InstallMissing
    )

    $tool = Get-Module -Name $Name -ListAvailable | Where-Object { $_.Version -eq $Version } | Select-Object -First 1
    if (-not $tool -and $InstallMissing) {
        if ($PSVersionTable.PSEdition -eq 'Desktop') {
            [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
            Install-PackageProvider -Name NuGet -MinimumVersion 2.8.5.201 -Scope CurrentUser -Force -ErrorAction SilentlyContinue | Out-Null
        }
        Install-Module -Name $Name -RequiredVersion $Version -Repository PSGallery -Scope CurrentUser -Force | Out-Null
        $tool = Get-Module -Name $Name -ListAvailable | Where-Object { $_.Version -eq $Version } | Select-Object -First 1
    }
    if (-not $tool) { throw "$Name $Version is required. Run Invoke-Build.ps1 -InstallTools to install the pinned tools." }
    return $tool
}

# Optional Pre-Gate A: Normalize file encodings to match .editorconfig / .gitattributes
if ($FixEncoding) {
    Write-GateBanner -Text 'Pre-Gate: Normalizing File Encodings'
    $utf8NoBom = [System.Text.UTF8Encoding]::new($false)

    $crlfFiles = Get-ChildItem -Path $repoRoot -File |
        Where-Object { $_.Extension -in @('.ps1', '.psm1', '.psd1', '.ps1xml') }

    $nestedTargets = $policy.Targets | Where-Object { $_ -like '*/*.ps1' }
    $crlfFiles = @($crlfFiles) + @(
        foreach ($rel in $nestedTargets) {
            Get-Item -LiteralPath (Join-Path -Path $repoRoot -ChildPath $rel)
        }
    )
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
        '.github\workflows\pester-evidence.yml',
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
        @{ Path = (Join-Path -Path $repoRoot -ChildPath 'en-US'); Filter = '*.help.txt' },
        @{ Path = (Join-Path -Path $repoRoot -ChildPath 'tools'); Filter = '*.py' },
        @{ Path = (Join-Path -Path $repoRoot -ChildPath 'tests/python'); Filter = '*.py' }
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
    Write-Information -MessageData 'Normalized CRLF (PS/XML) and LF (YAML/Docs/Config/Python) UTF-8 files.' -Tags 'Build' -InformationAction Continue
}

# The Pester suite also exercises nested build and hook checks that require the analyzer.
if (-not $SkipStatic -or -not $SkipTests) {
    $analyzer = Get-PinnedBuildModule -Name PSScriptAnalyzer -Version $policy.AnalyzerVersion -InstallMissing:$InstallTools
    if ($Format -or $CheckFormat) {
        Import-Module -Name $analyzer.Path -Force
    }
}

# Optional Pre-Gate B: Auto-format indentation & trailing whitespace via Invoke-Formatter
if ($Format -or $CheckFormat) {
    Write-GateBanner -Text 'Pre-Gate: PowerShell Formatting'
    $drift = [System.Collections.Generic.List[string]]::new()
    $stepTimer.Restart()
    $formattedCount = 0
    $scannedCount   = 0

    foreach ($relFile in $scriptTargets) {
        $fullPath = Join-Path $repoRoot $relFile
        if (-not (Test-Path -LiteralPath $fullPath -PathType Leaf)) { throw "Missing quality target: $relFile" }
        $scannedCount++

        $rawBytes = [System.IO.File]::ReadAllBytes($fullPath)
        $hasBom   = ($rawBytes.Length -ge 3 -and [System.BitConverter]::ToString($rawBytes, 0, 3) -eq 'EF-BB-BF')
        $encoding = [System.Text.UTF8Encoding]::new($hasBom)

        $original  = ([System.IO.File]::ReadAllText($fullPath) -replace "\r?\n", "`n").TrimEnd() + "`n"
        $formatted = Invoke-Formatter -ScriptDefinition $original -Settings $settingsPath -ErrorAction Stop
        $formatted = ($formatted -replace "\r?\n", "`n").TrimEnd() + "`n"

        if ($formatted -cne $original) {
            if ($CheckFormat) {
                $drift.Add($relFile)
                continue
            }
            [System.IO.File]::WriteAllText($fullPath, $formatted.Replace("`n", "`r`n"), $encoding)
            $formattedCount++
            Write-Information -MessageData "Auto-formatted $relFile" -Tags 'Build' -InformationAction Continue
        }
    }

    $stepTimer.Stop()
    if ($drift.Count -gt 0) { throw "Formatting drift: $($drift -join ', '). Run Invoke-Build.ps1 -Format." }
    $fmtDetail = if ($formattedCount -gt 0) { "$formattedCount of $scannedCount files updated" } else { "All $scannedCount files already formatted" }
    $gateResults.Add([PSCustomObject]@{
            Gate     = '0. Invoke-Formatter'
            Status   = 'PASSED'
            Detail   = $fmtDetail
            Duration = $stepTimer.Elapsed.ToString('mm\:ss\.ff')
        })
}

if (-not $SkipStatic) {
    # Gate 1: Module Manifest & XML Well-Formedness
    Write-GateBanner -Text 'Gate 1/4: Manifest & XML Validation'
    $stepTimer.Restart()

    $manifest = Test-ModuleManifest -Path $manifestPath -ErrorAction Stop

    foreach ($xmlName in @('PSAwake.Types.ps1xml', 'PSAwake.Format.ps1xml')) {
        $xmlPath = Join-Path $repoRoot $xmlName
        if (Test-Path -LiteralPath $xmlPath -PathType Leaf) {
            $null = [xml](Get-Content -LiteralPath $xmlPath -Raw -ErrorAction Stop)
        }
    }

    $workflowCheck = Join-Path -Path $repoRoot -ChildPath 'tools\psawake_check_workflows.py'
    if (Test-Path -LiteralPath $workflowCheck -PathType Leaf) {
        $pythonCmd = Get-Command -Name 'python' -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($null -ne $pythonCmd) {
            $pythonArgs = @($workflowCheck)
            & $pythonCmd.Source @pythonArgs | ForEach-Object -Process {
                Write-Information -MessageData $_ -InformationAction Continue
            }
            if ($LASTEXITCODE -ne 0) { throw 'Gate 1 Failed: Workflow expression validation failed. See checker diagnostics above.' }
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

    $findings     = [System.Collections.Generic.List[object]]::new()
    $checkedCount = 0

    # Run Invoke-ScriptAnalyzer in an isolated runspace so host debugger/coverage hooks (e.g. Pester 6 on PS 5.1) cannot mutate enumerated state
    for ($psaAttempt = 1; $psaAttempt -le 3; $psaAttempt++) {
        $findings.Clear()
        $checkedCount = 0
        $psaRunner = [powershell]::Create()
        try {
            $null = $psaRunner.AddCommand('Import-Module').AddParameter('Name', $analyzer.Path).AddParameter('ErrorAction', 'Stop')
            $null = $psaRunner.Invoke()
            if ($psaRunner.HadErrors) {
                throw $psaRunner.Streams.Error[0]
            }

            foreach ($relFile in $scriptTargets) {
                $fullFile = Join-Path $repoRoot $relFile
                if (-not (Test-Path -LiteralPath $fullFile -PathType Leaf)) { throw "Missing quality target: $relFile" }
                if ($relFile -notin @('PSScriptAnalyzerSettings.psd1', 'PSAwake.BuildSettings.psd1')) {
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
}

# Gate 3: Pinned Pester Unit & Integration Suite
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

    $pesterAvailable = Get-PinnedBuildModule -Name Pester -Version $policy.PesterVersion -InstallMissing:$InstallTools
    $loadedPester = Get-Module -Name Pester
    if ($loadedPester -and $loadedPester.Version -ne $pesterAvailable.Version) {
        throw "A different Pester version is loaded. Start a clean PowerShell session and use Pester $($policy.PesterVersion)."
    }
    if (-not $loadedPester) { Import-Module -Name $pesterAvailable.Path -Force }

    # Select only the configured contributor suites; exact-installer acceptance has its own container.
    if (-not $policy.ContainsKey('TestTargets') -or -not $policy.TestTargets) {
        throw 'PSAwake.BuildSettings.psd1 must list at least one contributor suite in TestTargets.'
    }
    $testPaths = @(
        foreach ($relative in $policy.TestTargets) {
            $testFile = Join-Path -Path $repoRoot -ChildPath $relative
            if (-not (Test-Path -LiteralPath $testFile -PathType Leaf)) { throw "Missing Pester test target: $relative" }
            $testFile
        }
    )
    $pesterConfig                  = New-PesterConfiguration
    $pesterConfig.Run.Path         = $testPaths
    $pesterConfig.Run.PassThru     = $true
    $pesterConfig.Output.Verbosity = $Verbosity

    if ($ReportTag) {
        $pesterConfig.TestResult.Enabled = $true
        $pesterConfig.TestResult.OutputFormat = 'NUnitXml'
        $pesterConfig.TestResult.OutputPath = Join-Path -Path $repoRoot -ChildPath "test-results-$ReportTag.xml"
    }
    if ($Coverage) {
        $coveragePaths = @(
            foreach ($relative in $policy.CoverageTargets) {
                $coverageFile = Join-Path -Path $repoRoot -ChildPath $relative
                if (-not (Test-Path -LiteralPath $coverageFile -PathType Leaf)) { throw "Missing coverage target: $relative" }
                $coverageFile
            }
        )
        $coverageName = if ($ReportTag) { "coverage-$ReportTag.xml" } else { 'coverage-local.xml' }

        $pesterConfig.CodeCoverage.Enabled               = $true
        $pesterConfig.CodeCoverage.Path                  = $coveragePaths
        $pesterConfig.CodeCoverage.CoveragePercentTarget = $MinCoverage
        $pesterConfig.CodeCoverage.OutputFormat          = 'JaCoCo'
        $pesterConfig.CodeCoverage.OutputPath            = (Join-Path -Path $repoRoot -ChildPath $coverageName)
    }

    $testResult = Invoke-Pester -Configuration $pesterConfig
    $stepTimer.Stop()

    if ($testResult.Result -ne 'Passed' -or $testResult.FailedCount -gt 0 -or $testResult.PassedCount -lt 1) {
        throw "Gate 3 Failed: $($testResult.Result); $($testResult.PassedCount) of $($testResult.TotalCount) tests passed."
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

        if ($rawCov -lt $MinCoverage) {
            throw "Gate 3 Failed: Code coverage $rawCov% is below target $MinCoverage%."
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
    $moduleVersion = $null
    if (-not $SkipStatic) {
        $moduleVersion = $manifest.Version.ToString()
    }
    elseif (Test-Path -LiteralPath $manifestPath -PathType Leaf) {
        # Version is optional metadata on the skip-static path, not a validation gate.
        try {
            $manifestData = Import-PowerShellDataFile -LiteralPath $manifestPath -ErrorAction Stop
            if ($manifestData.ContainsKey('ModuleVersion')) {
                $moduleVersion = [string]$manifestData['ModuleVersion']
            }
        }
        catch {
            Write-Verbose 'Could not read version metadata from PSAwake.psd1; returning a null Version.'
        }
    }

    [PSCustomObject]@{
        PSTypeName      = 'PSAwake.BuildResult'
        Succeeded       = $true
        Version         = $moduleVersion
        CoveragePercent = $coveragePercent
        TotalDuration   = $totalTimer.Elapsed
        Gates           = $gateResults.ToArray()
    }
}
