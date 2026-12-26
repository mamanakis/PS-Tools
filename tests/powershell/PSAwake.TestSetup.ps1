#Requires -Version 5.1

# Called from each contributor suite in its BeforeAll scope.
$script:repoRoot = Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent
$script:manifestPath = Join-Path $script:repoRoot 'PSAwake.psd1'

function Read-ManifestHashtable {
    [CmdletBinding()]
    [OutputType([hashtable])]
    param (
        [Parameter(Mandatory = $true)]
        [string]$Path
    )
    $tokens = $null
    $errors = $null
    $ast = [System.Management.Automation.Language.Parser]::ParseFile($Path, [ref]$tokens, [ref]$errors)
    $null = $tokens
    $null = $errors
    $htAst = $ast.Find({ param($node) $node -is [System.Management.Automation.Language.HashtableAst] }, $false)
    return $htAst.SafeGetValue()
}

Remove-Module -Name PSAwake -Force -ErrorAction SilentlyContinue
if (Get-TypeData -TypeName 'PSAwake.Status') {
    Remove-TypeData -TypeName 'PSAwake.Status' -ErrorAction SilentlyContinue
}
Import-Module $script:manifestPath -Force
