#Requires -Version 5.1
<#
.SYNOPSIS
    Verifies and optionally installs a signed stable release of PSAwake.

.DESCRIPTION
    Uses a trusted local Cosign v3 binary. Verifies the signed checksum manifest
    and installer hash before presenting the evidence and asking for approval.

.PARAMETER Tag
    Exact stable release tag. Defaults to the latest stable GitHub release.

.PARAMETER VerifyOnly
    Prints verification evidence without prompting or installing.
#>
[CmdletBinding()]
param (
    [string]$Tag,
    [switch]$VerifyOnly
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
if ($env:OS -ne 'Windows_NT') { throw 'PSAwake requires Windows.' }

$cosign = Get-Command -Name 'cosign.exe' -CommandType Application -ErrorAction SilentlyContinue |
    Select-Object -First 1
if (-not $cosign) { throw 'Install a trusted copy of Cosign v3 and put cosign.exe on PATH.' }

$repo = 'mamanakis/PS-Tools'
$project = "https://github.com/$repo"
if (-not $PSBoundParameters.ContainsKey('Tag')) {
    $release = Invoke-RestMethod -UseBasicParsing -Uri "https://api.github.com/repos/$repo/releases/latest" `
        -Headers @{ Accept = 'application/vnd.github+json' } -TimeoutSec 30
    $Tag = $release.tag_name
}
if ($Tag -cnotmatch '\Av(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\z') {
    throw 'Expected a stable release tag in the form vX.Y.Z.'
}

$assets = "$project/releases/download/$Tag"
$identity = "$project/.github/workflows/release.yml@refs/tags/$Tag"
$issuer = 'https://token.actions.githubusercontent.com'
$stage = Join-Path -Path ([IO.Path]::GetTempPath()) -ChildPath ('PSAwake-' + [guid]::NewGuid())
$null = New-Item -Path $stage -ItemType Directory
try {
    $sums = Join-Path -Path $stage -ChildPath 'SHA256SUMS.txt'
    $bundle = "$sums.sigstore.json"
    $installerName = 'Install-PSAwake.ps1'
    $installer = Join-Path -Path $stage -ChildPath $installerName

    Invoke-WebRequest -UseBasicParsing -Uri "$assets/SHA256SUMS.txt" -OutFile $sums -TimeoutSec 60
    Invoke-WebRequest -UseBasicParsing -Uri "$assets/SHA256SUMS.txt.sigstore.json" -OutFile $bundle -TimeoutSec 60
    & $cosign.Path verify-blob --bundle $bundle --certificate-identity $identity --certificate-oidc-issuer $issuer $sums
    if ($LASTEXITCODE -ne 0) { throw 'Cosign could not verify the checksum manifest. Nothing was installed.' }

    $escapedName = [regex]::Escape($installerName)
    $entries = @(Get-Content -LiteralPath $sums | Where-Object { $_ -cmatch "\A[0-9A-Fa-f]{64}  $escapedName\z" })
    if ($entries.Count -ne 1) { throw 'Expected exactly one signed checksum for the installer.' }
    $expected = ($entries[0].Substring(0, 64)).ToUpperInvariant()
    Invoke-WebRequest -UseBasicParsing -Uri "$assets/$installerName" -OutFile $installer -TimeoutSec 60
    $actual = (Get-FileHash -LiteralPath $installer -Algorithm SHA256).Hash
    if ($actual -cne $expected) { throw 'Installer SHA-256 does not match the signed checksum. Nothing was installed.' }

    Write-Information -InformationAction Continue -MessageData @"
Verified PSAwake ${Tag}: Cosign signature and installer SHA-256 both passed.
Release:   $project/releases/tag/$Tag
Workflow:  $project/blob/$Tag/.github/workflows/release.yml
Installer: $assets/$installerName
Checksums: $assets/SHA256SUMS.txt
Bundle:    $assets/SHA256SUMS.txt.sigstore.json
Signer:    $identity
Issuer:    $issuer
SHA-256:   $actual
"@
    if ($VerifyOnly) { return }
    if ((Read-Host 'Type INSTALL to install for the current user without importing the module') -cne 'INSTALL') {
        Write-Information 'Installation skipped.' -InformationAction Continue
        return
    }
    if ((Get-FileHash -LiteralPath $installer -Algorithm SHA256).Hash -cne $expected) {
        throw 'The installer changed after verification. Nothing was installed.'
    }
    & $installer -Scope CurrentUser -NoImport
}
finally {
    Remove-Item -LiteralPath $stage -Recurse -Force -ErrorAction SilentlyContinue
}
