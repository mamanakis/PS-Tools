#Requires -Version 5.1
<#
.SYNOPSIS
    Checks staged PowerShell content without editing the worktree or the Git index.
#>
[CmdletBinding()]
param (
    [Parameter()]
    [string]$RepositoryPath = (Split-Path -Path $PSScriptRoot -Parent)
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$root = (Resolve-Path -LiteralPath $RepositoryPath).ProviderPath

# The settings and source are read from the index, not from partially staged files on disk.
Set-Variable -Name PSNativeCommandUseErrorActionPreference -Value $false
$policy = & git --no-optional-locks -C $root show ':PSAwake.BuildSettings.psd1'
if ($LASTEXITCODE -ne 0) { throw 'Cannot read staged PSAwake.BuildSettings.psd1.' }
$stage = Join-Path -Path ([System.IO.Path]::GetTempPath()) -ChildPath ([guid]::NewGuid().ToString('N'))
$null = [System.IO.Directory]::CreateDirectory($stage)
try {
    $policyPath = Join-Path -Path $stage -ChildPath 'PSAwake.BuildSettings.psd1'
    $policy | Set-Content -LiteralPath $policyPath -Encoding UTF8
    $build = Import-PowerShellDataFile -LiteralPath $policyPath
    $changed = @(
        foreach ($relative in $build.Targets) {
            & git --no-optional-locks --literal-pathspecs -C $root diff --cached --quiet --no-ext-diff --diff-filter=ACMRT -- $relative
            if ($LASTEXITCODE -eq 1) { $relative }
            elseif ($LASTEXITCODE -ne 0) { throw "Cannot inspect staged path: $relative" }
        }
    )
    if ($changed.Count -eq 0) { return }

    $settings = & git --no-optional-locks -C $root show ':PSScriptAnalyzerSettings.psd1'
    if ($LASTEXITCODE -ne 0) { throw 'Cannot read staged PSScriptAnalyzerSettings.psd1.' }
    $settingsPath = Join-Path -Path $stage -ChildPath 'PSScriptAnalyzerSettings.psd1'
    $settings | Set-Content -LiteralPath $settingsPath -Encoding UTF8
    Import-Module -Name PSScriptAnalyzer -RequiredVersion $build.AnalyzerVersion -ErrorAction Stop

    foreach ($relative in $changed) {
        $staged = & git --no-optional-locks -C $root show ":$relative"
        if ($LASTEXITCODE -ne 0) { throw "Cannot read staged file: $relative" }
        $original = (($staged -join "`n").TrimEnd() + "`n")
        $formatted = Invoke-Formatter -ScriptDefinition $original -Settings $settingsPath
        if ([string]::IsNullOrEmpty($formatted)) { $formatted = '' }
        $formatted = ($formatted -replace '\r\n', "`n").TrimEnd() + "`n"
        if ($formatted -cne $original) {
            throw "Staged formatting differs: $relative. Run Invoke-Build.ps1 -Format, review the diff, and stage only the intended changes."
        }
    }
}
finally {
    Remove-Item -LiteralPath $stage -Recurse -Force
}
