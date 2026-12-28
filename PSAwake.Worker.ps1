#Requires -Version 5.1
# Internal entry point. Inputs and the readiness reply travel over redirected pipes.
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$reader = [IO.StreamReader]::new([Console]::OpenStandardInput(), [Text.Encoding]::UTF8, $true)
try { $line = $reader.ReadLine() }
finally { $reader.Dispose() }
if ([string]::IsNullOrWhiteSpace($line)) { exit 1 }
$module = Import-Module -Name (Join-Path -Path $PSScriptRoot -ChildPath 'PSAwake.psd1') -PassThru -ErrorAction Stop
& $module { param([string]$WorkerLine) Invoke-AwakeRequestWorker -Line $WorkerLine } $line
