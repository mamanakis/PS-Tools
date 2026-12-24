#Requires -Version 5.1
<#
.SYNOPSIS
    Checks staged PowerShell formatting and workflow expressions without editing the checkout.
.DESCRIPTION
    Reads candidate files and formatter settings from Git's index, including
    partially staged files. Loads the analyzer version pinned in the staged
    build settings. Workflow changes require Python and use the checker in
    the working tree to inspect temporary copies of indexed YAML files.
.PARAMETER RepositoryPath
    Git checkout to inspect. Defaults to the root above this script.
.EXAMPLE
    pwsh -NoProfile -File .\tools\Test-PSAwakeStagedFormatting.ps1
.LINK
    docs/governance/repository-tools.md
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
Set-Variable -Name PSNativeCommandUseErrorActionPreference -Value $false -Scope Local
$policy = & git --no-optional-locks -C $root show ':PSAwake.BuildSettings.psd1'
if ($LASTEXITCODE -ne 0) { throw 'Cannot read staged PSAwake.BuildSettings.psd1.' }
$stage = Join-Path -Path ([System.IO.Path]::GetTempPath()) -ChildPath ([guid]::NewGuid().ToString('N'))
$null = [System.IO.Directory]::CreateDirectory($stage)
try {
    $policyPath = Join-Path -Path $stage -ChildPath 'PSAwake.BuildSettings.psd1'
    $policy | Set-Content -LiteralPath $policyPath -Encoding UTF8
    $build = Import-PowerShellDataFile -LiteralPath $policyPath
    $workflowDiffArgs = @(
        '-c', 'core.quotePath=false', '--no-optional-locks', '-C', $root,
        'diff', '--cached', '--name-only', '--no-renames', '--diff-filter=AMT', '--',
        ':(glob).github/workflows/*.yml', ':(glob).github/workflows/*.yaml'
    )
    $stagedWorkflows = @(& git @workflowDiffArgs)
    if ($LASTEXITCODE -ne 0) { throw 'Cannot inspect staged workflow files.' }
    $stagedWorkflows = @($stagedWorkflows | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })

    if ($stagedWorkflows.Count -gt 0) {
        $workflowCheck = Join-Path -Path $root -ChildPath 'tools\psawake_check_workflows.py'
        $pythonCmd = Get-Command -Name 'python' -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($null -eq $pythonCmd -or -not (Test-Path -LiteralPath $workflowCheck -PathType Leaf)) {
            throw 'Staged workflow checks require Python on PATH and tools/psawake_check_workflows.py in the checkout.'
        }
        $pythonArgs = [System.Collections.Generic.List[string]]::new()
        $pythonArgs.Add($workflowCheck)
        foreach ($wfRel in $stagedWorkflows) {
            $wfContent = & git --no-optional-locks -C $root show ":$wfRel"
            if ($LASTEXITCODE -ne 0) { throw "Cannot read staged workflow: $wfRel" }
            $wfDest = Join-Path -Path $stage -ChildPath ([System.IO.Path]::GetFileName($wfRel))
            [System.IO.File]::WriteAllText($wfDest, (($wfContent -join "`n") + "`n"), [System.Text.UTF8Encoding]::new($false))
            $pythonArgs.Add($wfDest)
        }
        $checkArgs = $pythonArgs.ToArray()
        & $pythonCmd.Source @checkArgs | ForEach-Object -Process {
            Write-Information -MessageData $_ -InformationAction Continue
        }
        if ($LASTEXITCODE -ne 0) { throw 'Staged workflow validation failed. See checker diagnostics above.' }
    }

    $changed = @(
        foreach ($relative in $build.Targets) {
            & git --no-optional-locks --literal-pathspecs -C $root diff --cached --quiet --no-ext-diff --no-renames --diff-filter=AMT -- $relative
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
    try { Remove-Item -LiteralPath $stage -Recurse -Force -ErrorAction Stop }
    catch { Write-Warning -Message "Could not remove temporary validation directory '$stage'." -WarningAction Continue }
}
