#Requires -Version 5.1
<#
.SYNOPSIS
    Runs the exact-installer acceptance suite in the current Windows PowerShell edition.
.DESCRIPTION
    Uses the repository's pinned Pester version, writes an NUnit report, and fails
    if the suite is incomplete or any case does not pass. Verify the installer hash
    against trusted build evidence before calling this script. Run in a fresh process.
.PARAMETER InstallerPath
    Path to the generated installer under test.
.PARAMETER Version
    Expected module version from the source revision that built the installer.
.PARAMETER ExpectedEdition
    Expected edition of the test process. Defaults to the current edition for local runs.
.PARAMETER ReportPath
    Path to the NUnit XML report to write.
.PARAMETER InstallTools
    Installs the pinned Pester version from PSGallery if it is missing.
.EXAMPLE
    .\tools\Test-PSAwakeInstallerAcceptance.ps1 -InstallerPath .\dist\Install-PSAwake.ps1 -Version 2.5.5 -ReportPath .\test-results-acceptance.xml
.LINK
    docs/governance/repository-tools.md
#>
[CmdletBinding()]
[OutputType([pscustomobject])]
param (
    [Parameter(Mandatory = $true)]
    [string]$InstallerPath,

    [Parameter(Mandatory = $true)]
    [version]$Version,

    [Parameter()]
    [ValidateSet('Core', 'Desktop')]
    [string]$ExpectedEdition = $PSVersionTable.PSEdition,

    [Parameter(Mandatory = $true)]
    [string]$ReportPath,

    [Parameter()]
    [switch]$InstallTools
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
if ($env:OS -ne 'Windows_NT' -or $PSVersionTable.PSEdition -cne $ExpectedEdition) {
    throw "Installer acceptance requires Windows and the $ExpectedEdition PowerShell edition."
}
$installer = Get-Item -LiteralPath $InstallerPath
if ($installer -isnot [System.IO.FileInfo]) { throw 'InstallerPath must name a file.' }
$repoRoot = Split-Path -Path $PSScriptRoot -Parent
$pins = Import-PowerShellDataFile -LiteralPath (Join-Path -Path $repoRoot -ChildPath 'PSAwake.BuildSettings.psd1')
$pesterVersion = [version]$pins.PesterVersion
$loadedPester = Get-Module -Name Pester
if ($loadedPester -and $loadedPester.Version -ne $pesterVersion) {
    throw "Start a fresh PowerShell process for acceptance with Pester $pesterVersion."
}
if ($InstallTools -and -not (Get-Module -Name Pester -ListAvailable | Where-Object -Property Version -EQ $pesterVersion)) {
    if ($ExpectedEdition -eq 'Desktop') {
        [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
        Install-PackageProvider -Name NuGet -MinimumVersion 2.8.5.201 -Scope CurrentUser -Force | Out-Null
    }
    Install-Module -Name Pester -RequiredVersion $pesterVersion -Repository PSGallery -Scope CurrentUser -Force | Out-Null
}
if (-not $loadedPester) { Import-Module -Name Pester -RequiredVersion $pesterVersion }

$suite = Join-Path -Path $repoRoot -ChildPath 'tests/acceptance/PSAwake.Installer.Tests.ps1'
$moduleDirectory = if ($ExpectedEdition -eq 'Core') { 'PowerShell' } else { 'WindowsPowerShell' }
$container = New-PesterContainer -Path $suite -Data @{
    InstallerPath   = $installer.FullName
    Version         = $Version.ToString()
    Edition         = $ExpectedEdition
    ModuleDirectory = $moduleDirectory
}
$config = New-PesterConfiguration
$config.Run.Container = @($container)
$config.Run.PassThru = $true
$config.Output.Verbosity = 'Normal'
$config.TestResult.Enabled = $true
$config.TestResult.OutputFormat = 'NUnitXml'
$config.TestResult.OutputPath = $ReportPath
$result = Invoke-Pester -Configuration $config

# Keep the minimum in one place; an empty or partially discovered suite must not pass.
$minimumCases = 16
if ($result.Result -ne 'Passed' -or $result.TotalCount -lt $minimumCases -or $result.PassedCount -ne $result.TotalCount) {
    throw "Exact-installer acceptance did not pass: $($result.PassedCount)/$($result.TotalCount) passed; at least $minimumCases cases required."
}
[PSCustomObject]@{
    Result       = $result.Result
    PassedCount  = $result.PassedCount
    TotalCount   = $result.TotalCount
    SkippedCount = $result.SkippedCount
}
