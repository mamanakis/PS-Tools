#Requires -Version 5.1
<#
.SYNOPSIS
    Generates AI Agent configuration files and skills metadata for the repository.

.DESCRIPTION
    Thin wrapper around the PSAwake module's Export-AwakeAgentSkills cmdlet.
    Imports the local PSAwake.psd1 manifest and forwards parameters to Export-AwakeAgentSkills.

.PARAMETER Path
    Target root directory where AGENTS.md, CLAUDE.md, and .agents/skills/keep-alive/SKILL.md
    are written or cleaned. Defaults to the repository root.

.PARAMETER Clean
    Removes only unchanged agent configuration files created by PSAwake.

.PARAMETER Force
    Overwrites existing agent configuration files without prompting.

.PARAMETER PassThru
    Returns a PSAwake.AgentSkillsExport summary object detailing generated or removed paths.

.EXAMPLE
    .\Export-AwakeAgentSkills.ps1
    Generates AGENTS.md, CLAUDE.md, and .agents/skills/keep-alive/SKILL.md in the repository root.

.EXAMPLE
    .\Export-AwakeAgentSkills.ps1 -Force -PassThru
    Overwrites existing agent files and outputs the export summary object.
#>
[CmdletBinding(SupportsShouldProcess = $true)]
[OutputType([pscustomobject])]
param (
    [Parameter()]
    [ValidateNotNullOrEmpty()]
    [string]$Path = $PSScriptRoot,

    [Parameter()]
    [switch]$Clean,

    [Parameter()]
    [switch]$Force,

    [Parameter()]
    [switch]$PassThru
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$manifestPath = Join-Path -Path $PSScriptRoot -ChildPath 'PSAwake.psd1'
# Do not reload the module: its unload handler can release an active wake request.
Import-Module -Name $manifestPath

$forwardParams = @{
    Path = $Path
}
if ($Clean) {
    $forwardParams['Clean'] = $true
}
if ($Force) {
    $forwardParams['Force'] = $true
}
if ($PassThru) {
    $forwardParams['PassThru'] = $true
}
if ($PSBoundParameters.ContainsKey('WhatIf')) {
    $forwardParams['WhatIf'] = [bool]$WhatIfPreference
}
if ($PSBoundParameters.ContainsKey('Confirm')) {
    $forwardParams['Confirm'] = $PSBoundParameters['Confirm']
}

Export-AwakeAgentSkills @forwardParams
