#Requires -Version 5.1
<#
.SYNOPSIS
    Primary repository CLI entry point for PSAwake operations and AI agent bootstrapping.

.DESCRIPTION
    Imports the local PSAwake module manifest and dispatches repository-level CLI actions,
    including exporting AI agent configuration files and keep-alive skills via -ExportAgentSkills.

.PARAMETER ExportAgentSkills
    Exports AGENTS.md, CLAUDE.md, and .agents/skills/keep-alive/SKILL.md using Export-AwakeAgentSkills.

.PARAMETER Path
    Target root directory for agent skill export or cleanup. Defaults to the repository root.

.PARAMETER Clean
    Removes unchanged files created by PSAwake when used with -ExportAgentSkills.

.PARAMETER Force
    Overwrites existing agent configuration files instead of skipping them.
    Does not bypass -WhatIf or -Confirm.

.PARAMETER PassThru
    Returns a PSAwake.AgentSkillsExport summary object detailing generated or removed paths.

.EXAMPLE
    .\PSAwake.ps1 -ExportAgentSkills -Path ..\awake-workspace
    Generates the agent files in a separate workspace rather than the source checkout.

.EXAMPLE
    .\PSAwake.ps1 -ExportAgentSkills -Path ..\awake-workspace -Force -Confirm -PassThru
    Overwrites existing agent files and returns a PSAwake.AgentSkillsExport summary object.
#>
[CmdletBinding(SupportsShouldProcess = $true)]
[OutputType([pscustomobject])]
param (
    [Parameter()]
    [switch]$ExportAgentSkills,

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

if ($ExportAgentSkills) {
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
    return
}

Get-AwakeStatus
