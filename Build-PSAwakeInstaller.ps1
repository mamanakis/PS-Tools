#Requires -Version 5.1
<#
.SYNOPSIS
    Compiles Install-PSAwake.ps1 directly from PSAwake repository source files.

.DESCRIPTION
    Reads the manifest's runtime payload, including the detached worker script, validates
    manifest/XML/AST syntax, computes UTF-8 BOM
    SHA-256 hashes, embeds all payloads as human-readable PowerShell strings (immune to
    nested here-string collisions), and verifies the compiled installer AST. The generated
    installer uses UTF-8 with BOM so Windows PowerShell 5.1 decodes the embedded text.

.PARAMETER SourcePath
    Directory containing PSAwake source files. Defaults to the script's directory.
    Relative source paths are resolved from the current PowerShell filesystem location.

.PARAMETER OutputPath
    Destination file path for the generated single-file installer.
    Defaults to dist\Install-PSAwake.ps1 under SourcePath. Relative output
    paths are resolved from the current PowerShell filesystem location.

.EXAMPLE
    .\Build-PSAwakeInstaller.ps1
    Compiles .\dist\Install-PSAwake.ps1 using the current version in PSAwake.psd1.

.LINK
    https://github.com/mamanakis/PS-Tools/blob/main/docs/operations/installation-and-deployment.md
#>
[CmdletBinding()]
[OutputType([System.IO.FileInfo])]
param (
    [Parameter()]
    [string]$SourcePath,

    [Parameter()]
    [string]$OutputPath
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

if ([string]::IsNullOrWhiteSpace($SourcePath)) {
    $SourcePath = if (-not [string]::IsNullOrWhiteSpace($PSScriptRoot)) {
        $PSScriptRoot
    }
    else {
        (Get-Location).ProviderPath
    }
}

$sourceLocation = Resolve-Path -LiteralPath $SourcePath
if ($sourceLocation.Provider.Name -ne 'FileSystem') { throw 'SourcePath must be a filesystem path.' }
$SourcePath = $sourceLocation.ProviderPath

if ([string]::IsNullOrWhiteSpace($OutputPath)) {
    $OutputPath = Join-Path $SourcePath 'dist\Install-PSAwake.ps1'
}
$outputProvider = $null
$outputDrive = $null
$OutputPath = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath(
    $OutputPath, [ref]$outputProvider, [ref]$outputDrive
)
if ($outputProvider.Name -ne 'FileSystem') { throw 'OutputPath must be a filesystem path.' }

# 1. Read the runtime payload inventory from the manifest, then validate each source.
$psd1Path = Join-Path -Path $SourcePath -ChildPath 'PSAwake.psd1'
$manifestData = Import-PowerShellDataFile -LiteralPath $psd1Path -ErrorAction Stop
if (-not $manifestData.ContainsKey('FileList') -or -not $manifestData.FileList) {
    throw 'PSAwake.psd1 must list its runtime payload in FileList.'
}
$requiredFiles = @($manifestData.FileList)

$manifestReferences = @('PSAwake.psd1', 'PSAwake.Worker.ps1', 'en-US/about_PSAwake.help.txt')
foreach ($field in @('RootModule', 'TypesToProcess', 'FormatsToProcess')) {
    foreach ($reference in $manifestData[$field]) {
        if ($reference) { $manifestReferences += ([string]$reference).Replace('\', '/') }
    }
}
foreach ($reference in $manifestReferences) {
    if ($reference -cnotin $requiredFiles) {
        throw "The payload inventory (FileList) is missing '$reference'."
    }
}
# FileList describes Windows destinations, even when the builder runs elsewhere.
$payloadPaths = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
foreach ($file in $requiredFiles) {
    if ($file -isnot [string] -or $file -cnotmatch '\A[A-Za-z0-9_][A-Za-z0-9_.-]*(?:/[A-Za-z0-9_][A-Za-z0-9_.-]*)*\z' -or
        $file -match '\.(?:/|\z)' -or $file -match '(?:\A|/)(?:CON|PRN|AUX|NUL|COM[1-9]|LPT[1-9])(?=\.|/|\z)') {
        throw "Invalid relative runtime payload path in FileList: '$file'."
    }
    if (-not $payloadPaths.Add($file)) {
        throw "FileList contains a duplicate runtime payload path (Windows case-insensitive): '$file'."
    }
}
foreach ($file in $requiredFiles) {
    $ancestor = $file
    while ($ancestor.Contains('/')) {
        $ancestor = $ancestor.Substring(0, $ancestor.LastIndexOf('/'))
        if ($payloadPaths.Contains($ancestor)) {
            throw "FileList contains overlapping file and directory paths: '$ancestor' and '$file'."
        }
    }
}
foreach ($file in $requiredFiles) {
    $full = Join-Path -Path $SourcePath -ChildPath $file
    if (-not (Test-Path -LiteralPath $full -PathType Leaf)) {
        throw "Required source file missing: '$full'"
    }
}

$manifest = Test-ModuleManifest -Path $psd1Path -ErrorAction Stop
$version = $manifest.Version.ToString()

foreach ($xmlFile in @('PSAwake.Types.ps1xml', 'PSAwake.Format.ps1xml')) {
    $null = [xml](Get-Content -LiteralPath (Join-Path $SourcePath $xmlFile) -Raw)
}

foreach ($scriptFile in @('PSAwake.psm1', 'PSAwake.Worker.ps1')) {
    $scriptTokens = $null
    $scriptErrors = $null
    $null = [System.Management.Automation.Language.Parser]::ParseFile(
        (Join-Path $SourcePath $scriptFile),
        [ref]$scriptTokens,
        [ref]$scriptErrors
    )
    if ($scriptErrors.Count -gt 0) {
        throw "Syntax error(s) in ${scriptFile}: $($scriptErrors[0].Message)"
    }
}

# 2. Normalize payloads to CRLF, compute UTF-8 BOM SHA-256 hashes, and build literal entries
$utf8Bom = [System.Text.UTF8Encoding]::new($true)
$preamble = $utf8Bom.GetPreamble()
$sha256 = [System.Security.Cryptography.SHA256]::Create()

$payloadEntries = [System.Text.StringBuilder]::new()

try {
    foreach ($file in $requiredFiles) {
        $rawPath = (Resolve-Path -LiteralPath (Join-Path -Path $SourcePath -ChildPath $file)).ProviderPath
        $rawContent = [System.IO.File]::ReadAllText($rawPath)
        $normalized = ($rawContent -replace "\r?\n", "`r`n").TrimEnd() + "`r`n"

        $bodyBytes = $utf8Bom.GetBytes($normalized)
        $allBytes = [byte[]]::new($preamble.Length + $bodyBytes.Length)
        [Array]::Copy($preamble, 0, $allBytes, 0, $preamble.Length)
        [Array]::Copy($bodyBytes, 0, $allBytes, $preamble.Length, $bodyBytes.Length)

        $hashHex = ([System.BitConverter]::ToString($sha256.ComputeHash($allBytes))).Replace('-', '')
        # PowerShell treats straight and typographic single quotation marks as delimiters.
        $escaped = [regex]::Replace($normalized, '[\u0027\u2018\u2019\u201A\u201B]', '$0$0')

        [void]$payloadEntries.AppendLine("`$files['$file'] = @{")
        [void]$payloadEntries.AppendLine("    Sha256  = '$hashHex'")
        [void]$payloadEntries.AppendLine("    Content = '$escaped'")
        [void]$payloadEntries.AppendLine("}")
        [void]$payloadEntries.AppendLine()
    }
}
finally {
    $sha256.Dispose()
}

# 3. Assemble self-contained Install-PSAwake.ps1
$installerTemplate = @'
#Requires -Version 5.1
<#
.SYNOPSIS
    Self-contained offline installer and uninstaller for PSAwake v__MODULE_VERSION__.
    Auto-generated by Build-PSAwakeInstaller.ps1 -- do not edit manually.

.DESCRIPTION
    Stages, SHA-256-verifies, and transactionally installs PSAwake runtime and conceptual
    help files for Windows PowerShell 5.1 (Desktop) and/or PowerShell 7+ (Core), optionally
    configuring an idempotent $PROFILE prompt indicator or cleanly uninstalling the module.
    Profiles that cannot be parsed safely in the running PowerShell edition are left unchanged.

.PARAMETER Edition
    Target PowerShell edition(s): 'All' (5.1 and 7+), 'Desktop' (5.1), or 'Core' (7+).

.PARAMETER Scope
    Installation scope: 'CurrentUser' (no admin required) or 'AllUsers' (requires elevation).

.PARAMETER DocumentsRoot
    Overrides the user Documents root directory for CurrentUser module and $PROFILE paths.
    Relative paths are resolved from the current PowerShell filesystem location.

.PARAMETER AddPromptBadge
    Idempotently adds or updates the PSAwake status badge wrapper in target $PROFILE files.

.PARAMETER NoImport
    Skips importing PSAwake and running Get-AwakeStatus after installing files to disk.
    Useful for silent provisioning and cross-edition staging. Without this switch, automatic
    import is still deferred if the loaded module has a wake request on the calling thread
    or cannot be queried. This switch does not skip manifest validation or execution policy.
    Use the verified ZIP for managed AllSigned deployments.

.PARAMETER Uninstall
    Removes all installed PSAwake versions for the selected editions and scope,
    and removes the managed prompt block from the approved CurrentUser profiles.
    Defers an edition if its loaded module has a wake request or pending restoration
    on the calling thread, or its status cannot be checked.

.EXAMPLE
    .\Install-PSAwake.ps1 -AddPromptBadge
    Installs PSAwake for CurrentUser across PowerShell 5.1 and 7+ and enables the prompt badge.

.EXAMPLE
    .\Install-PSAwake.ps1 -Edition All -NoImport
    Stages and verifies PSAwake module files without importing the module into the session.

.EXAMPLE
    .\Install-PSAwake.ps1 -Uninstall
    Removes installed PSAwake module folders and strips the managed $PROFILE prompt snippet.

.LINK
    https://github.com/mamanakis/PS-Tools/blob/main/docs/operations/installation-and-deployment.md
#>
[CmdletBinding(SupportsShouldProcess = $true)]
param (
    [Parameter()]
    [ValidateSet('All', 'Desktop', 'Core')]
    [string]$Edition = 'All',

    [Parameter()]
    [ValidateSet('CurrentUser', 'AllUsers')]
    [string]$Scope = 'CurrentUser',

    [Parameter()]
    [ValidateNotNullOrEmpty()]
    [string]$DocumentsRoot = [Environment]::GetFolderPath('MyDocuments'),

    [Parameter()]
    [switch]$AddPromptBadge,

    [Parameter()]
    [switch]$NoImport,

    [Parameter()]
    [switch]$Uninstall
)

& {
    param (
        [string]$Edition,
        [string]$Scope,
        [string]$DocumentsRoot,
        [bool]$AddPromptBadge,
        [bool]$NoImport,
        [bool]$Uninstall,
        [System.Management.Automation.PSCmdlet]$CallerCmdlet,
        [bool]$IsWhatIf,
        [scriptblock]$Approve
    )

    Set-StrictMode -Version Latest
    $ErrorActionPreference = 'Stop'

    # Private callback seam: the public entry point always uses PowerShell ShouldProcess.
    if ($null -eq $Approve) {
        $Approve = { param ($Target, $Action) $CallerCmdlet.ShouldProcess($Target, $Action) }
    }

    if ($env:OS -ne 'Windows_NT') {
        throw 'PSAwake requires a Windows operating system.'
    }

    if ($Scope -eq 'AllUsers') {
        $principal = [Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
        if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
            throw 'Installing or uninstalling with -Scope AllUsers requires an elevated Administrator session.'
        }
    }

    $moduleVersion = '__MODULE_VERSION__'
    $utf8Bom       = [System.Text.UTF8Encoding]::new($true)
    $docsPath = $null
    if ($Scope -eq 'CurrentUser') {
        if ([string]::IsNullOrWhiteSpace($DocumentsRoot)) { throw 'Specify a DocumentsRoot filesystem path.' }
        $documentsProvider = $null
        $documentsDrive = $null
        $docsPath = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath(
            $DocumentsRoot, [ref]$documentsProvider, [ref]$documentsDrive
        )
        if ($documentsProvider.Name -ne 'FileSystem') { throw 'DocumentsRoot must be a filesystem path.' }
    }
    $progFiles = $env:ProgramFiles

    $targets = [System.Collections.Generic.List[pscustomobject]]::new()
    if ($Edition -in @('All', 'Desktop')) {
        $baseMod = if ($Scope -eq 'AllUsers') { Join-Path $progFiles 'WindowsPowerShell\Modules' } else { Join-Path $docsPath 'WindowsPowerShell\Modules' }
        $targets.Add([PSCustomObject]@{
            Edition    = 'Desktop (5.1)'
            ModuleRoot = Join-Path $baseMod 'PSAwake'
            VersionDir = Join-Path $baseMod "PSAwake\$moduleVersion"
            Profile    = if ($Scope -eq 'CurrentUser') { Join-Path $docsPath 'WindowsPowerShell\Microsoft.PowerShell_profile.ps1' }
        })
    }
    if ($Edition -in @('All', 'Core')) {
        $baseMod = if ($Scope -eq 'AllUsers') { Join-Path $progFiles 'PowerShell\Modules' } else { Join-Path $docsPath 'PowerShell\Modules' }
        $targets.Add([PSCustomObject]@{
            Edition    = 'Core (7+)'
            ModuleRoot = Join-Path $baseMod 'PSAwake'
            VersionDir = Join-Path $baseMod "PSAwake\$moduleVersion"
            Profile    = if ($Scope -eq 'CurrentUser') { Join-Path $docsPath 'PowerShell\Microsoft.PowerShell_profile.ps1' }
        })
    }

    $promptStartMarker = '# >>> PSAwake Prompt Indicator >>>'
    $promptEndMarker   = '# <<< PSAwake Prompt Indicator <<<'

    $files = [ordered]@{}

__EMBEDDED_PAYLOADS__
    $promptSnippet = @"
$promptStartMarker
if (-not (Test-Path Variable:\Global:__OriginalPrompt)) {
    `$global:__OriginalPrompt = `$function:prompt
}
function global:prompt {
    try {
        `$st = Get-AwakeStatus -ErrorAction SilentlyContinue
        if (`$st -and `$st.IsSessionActive -and `$st.PromptBadge) {
            Write-Host "`$(`$st.PromptBadge) " -NoNewline -ForegroundColor Green
        }
    }
    catch {}
    & `$global:__OriginalPrompt
}
$promptEndMarker
"@

    function Invoke-AwakeStageActivation {
        [CmdletBinding()]
        [OutputType([void])]
        param(
            [Parameter(Mandatory = $true)][string]$StageDir,
            [Parameter(Mandatory = $true)][string]$VersionDir
        )

        $versionName = [IO.Path]::GetFileName($VersionDir)
        $delays = @(100, 250, 500)
        # HRESULT_FROM_WIN32: ERROR_ACCESS_DENIED (5), ERROR_SHARING_VIOLATION (32), ERROR_LOCK_VIOLATION (33).
        $retryableHResults = @(-2147024891, -2147024864, -2147024863)
        for ($attempt = 0; $attempt -le $delays.Count; $attempt++) {
            try {
                # A same-parent rename refuses an occupied destination rather than moving into it.
                Rename-Item -LiteralPath $StageDir -NewName $versionName -Force -Confirm:$false -ErrorAction Stop
                return
            }
            catch {
                $hresult = $_.Exception.GetBaseException().HResult
                if ($attempt -ge $delays.Count -or $hresult -notin $retryableHResults) { throw }

                $canRetry = $false
                try {
                    $canRetry = (Test-Path -LiteralPath $StageDir -PathType Container -ErrorAction Stop) -and
                        -not (Test-Path -LiteralPath $VersionDir -ErrorAction Stop)
                }
                catch { Write-Verbose 'Could not verify the staging and destination paths for an activation retry.' }
                if (-not $canRetry) { throw }

                $delay = $delays[$attempt]
                Write-Verbose ('Retrying staged module activation in {0} ms (HRESULT 0x{1:X8}).' -f $delay, $hresult)
                Start-Sleep -Milliseconds $delay
            }
        }
    }

    function Update-AwakeInstallerProfile {
        param (
            [string]$Path,
            [switch]$Remove
        )

        $exists = [System.IO.File]::Exists($Path)
        if ($Remove -and -not $exists) { return 'Unchanged' }
        if ($exists -and ([System.IO.File]::GetAttributes($Path) -band [System.IO.FileAttributes]::ReparsePoint)) {
            Write-Warning "PSAwake left the linked profile unchanged: $Path"
            return 'Skipped'
        }

        [byte[]]$original = @()
        if ($exists) { $original = [System.IO.File]::ReadAllBytes($Path) }
        $header = if ($original.Length -gt 0) {
            [System.BitConverter]::ToString($original, 0, [math]::Min(4, $original.Length))
        } else { '' }
        # Use strict decoding and preserve the original BOM, if present.
        $encoding = switch -Regex ($header) {
            '^FF-FE-00-00' { [System.Text.UTF32Encoding]::new($false, $true, $true); break }
            '^00-00-FE-FF' { [System.Text.UTF32Encoding]::new($true, $true, $true); break }
            '^FF-FE' { [System.Text.UnicodeEncoding]::new($false, $true, $true); break }
            '^FE-FF' { [System.Text.UnicodeEncoding]::new($true, $true, $true); break }
            '^EF-BB-BF' { [System.Text.UTF8Encoding]::new($true, $true); break }
            default { [System.Text.UTF8Encoding]::new($false, $true) }
        }
        $preamble = $encoding.GetPreamble()
        try {
            $text = $encoding.GetString($original, $preamble.Length, $original.Length - $preamble.Length)
        }
        catch {
            Write-Warning "PSAwake left the profile unchanged because its encoding could not be decoded safely: $Path"
            return 'Skipped'
        }
        $originalKey = [System.Convert]::ToBase64String($original)
        [byte[]]$roundTrip = $preamble + $encoding.GetBytes($text)
        if ($text.IndexOf([char]0) -ge 0 -or [System.Convert]::ToBase64String($roundTrip) -cne $originalKey) {
            Write-Warning "PSAwake left the profile unchanged because its encoding could not be preserved: $Path"
            return 'Skipped'
        }

        # Match only complete standalone marker lines. Do not guess at damaged or duplicate blocks.
        $startLine = '(?<![^\r\n])[ \t]*' + [regex]::Escape($promptStartMarker) + '[ \t]*(?=\r|\n|\z)'
        $endLine = '(?<![^\r\n])[ \t]*' + [regex]::Escape($promptEndMarker) + '[ \t]*(?=\r|\n|\z)'
        $starts = [regex]::Matches($text, $startLine)
        $ends = [regex]::Matches($text, $endLine)
        $hasMarkers = $starts.Count -gt 0 -or $ends.Count -gt 0
        if ($Remove -and -not $hasMarkers) { return 'Unchanged' }
        if ($hasMarkers -and ($starts.Count -ne 1 -or $ends.Count -ne 1 -or $starts[0].Index -ge $ends[0].Index)) {
            Write-Warning "PSAwake left the profile unchanged because its prompt markers are ambiguous: $Path"
            return 'Skipped'
        }
        if ($text -match '(?<![^\r\n])[ \t]*# SIG # Begin signature block(?=\r|\n|\z)') {
            Write-Warning "PSAwake left the signed profile unchanged: $Path"
            return 'Skipped'
        }

        $tokens = $null
        $parseErrors = $null
        $null = [System.Management.Automation.Language.Parser]::ParseInput($text, [ref]$tokens, [ref]$parseErrors)
        if ($parseErrors.Count -gt 0) {
            Write-Warning "PSAwake left the profile unchanged because it has PowerShell parse errors in this host: $Path"
            return 'Skipped'
        }

        $newlinePattern = '\r\n|\n|\r'
        $newline = [regex]::Match($text, $newlinePattern).Value
        if (-not $newline) { $newline = "`r`n" }
        $prefix = $text
        $suffix = ''
        $endBreak = $newline
        $separator = 0
        if ($hasMarkers) {
            $start = $starts[0]
            $end = $ends[0]
            # Do not treat marker text inside a here-string as managed profile content.
            $commentTokens = @($tokens | Where-Object {
                $_.Kind -eq 'Comment' -and ($_.Extent.Text.TrimEnd() -ceq $promptStartMarker -or $_.Extent.Text.TrimEnd() -ceq $promptEndMarker)
            })
            $startOffset = $start.Index + $start.Length - $start.Value.TrimStart().Length
            $endOffset = $end.Index + $end.Length - $end.Value.TrimStart().Length
            if ($commentTokens.Count -ne 2 -or $commentTokens[0].Extent.StartOffset -ne $startOffset -or
                $commentTokens[1].Extent.StartOffset -ne $endOffset) {
                Write-Warning "PSAwake left the profile unchanged because its markers are not standalone comments: $Path"
                return 'Skipped'
            }
            $prefix = $text.Substring(0, $start.Index)
            $afterEnd = $text.Substring($end.Index + $end.Length)
            $endBreak = [regex]::Match($afterEnd, '\A(?:\r\n|\n|\r)').Value
            $suffix = $afterEnd.Substring($endBreak.Length)
            $bodyStart = $start.Index + $start.Length
            $body = $text.Substring($bodyStart, $end.Index - $bodyStart)
            $separatorMarker = [regex]::Match($body, '\A(?:\r\n|\n|\r)# PSAwake profile separator: ([01])(?=\r|\n|\z)')
            if ($separatorMarker.Success) { $separator = [int]$separatorMarker.Groups[1].Value }
        }
        elseif ($prefix.Length -gt 0 -and $prefix -notmatch '[\r\n]\z') {
            $prefix += $newline
            $separator = 1
        }

        if ($Remove) {
            # Remove our added separator only when the badge is still at EOF. A suffix
            # may be user content that needs the line break to remain separate.
            if ($separator -eq 1 -and $suffix.Length -eq 0) {
                $prefix = [regex]::Replace($prefix, '(?:\r\n|\n|\r)\z', '')
            }
            $updated = $prefix + $suffix
        }
        else {
            $snippet = $promptSnippet.Insert($promptStartMarker.Length, "`n# PSAwake profile separator: $separator")
            $snippet = $snippet.TrimEnd([char[]]"`r`n") -replace $newlinePattern, $newline
            $updated = $prefix + $snippet + $endBreak + $suffix
        }
        if ($updated -ceq $text) { return 'Unchanged' }

        $tokens = $null
        $parseErrors = $null
        $null = [System.Management.Automation.Language.Parser]::ParseInput($updated, [ref]$tokens, [ref]$parseErrors)
        if ($parseErrors.Count -gt 0) {
            Write-Warning "PSAwake left the profile unchanged because the proposed badge edit would cause PowerShell parse errors: $Path"
            return 'Skipped'
        }
        if (-not $Remove) {
            $openingToken = @($tokens | Where-Object {
                $_.Kind -eq 'Comment' -and $_.Extent.StartOffset -eq $prefix.Length -and $_.Extent.Text.TrimEnd() -ceq $promptStartMarker
            })
            if ($openingToken.Count -ne 1) {
                Write-Warning "PSAwake left the profile unchanged because the new badge would not start at a standalone comment: $Path"
                return 'Skipped'
            }
        }
        [byte[]]$replacement = $preamble + $encoding.GetBytes($updated)
        $parent = [System.IO.Path]::GetDirectoryName($Path)
        $null = [System.IO.Directory]::CreateDirectory($parent)
        $stamp = [guid]::NewGuid().ToString('N')
        $temp = "$Path.psawake-$stamp.tmp"
        $backup = "$Path.psawake-$stamp.bak"
        $stream = [System.IO.File]::Open($temp, [System.IO.FileMode]::CreateNew, [System.IO.FileAccess]::Write, [System.IO.FileShare]::None)
        try {
            try { $stream.Write($replacement, 0, $replacement.Length) }
            finally { $stream.Dispose() }
            if ($exists) {
                if (([System.IO.File]::GetAttributes($Path) -band [System.IO.FileAttributes]::ReparsePoint) -or
                    [System.Convert]::ToBase64String([System.IO.File]::ReadAllBytes($Path)) -cne $originalKey) {
                    throw "Profile changed during the PSAwake edit; refusing to replace $Path"
                }
                [System.IO.File]::Replace($temp, $Path, $backup)
                Write-Information "Updated PSAwake prompt block in $Path (backup: $backup)" -InformationAction Continue
            }
            else {
                [System.IO.File]::Move($temp, $Path)
                Write-Information "Configured PSAwake prompt block in $Path" -InformationAction Continue
            }
        }
        finally {
            [System.IO.File]::Delete($temp)
        }
        return 'Updated'
    }

    if ($Uninstall) {
        $profileTargets = [System.Collections.Generic.List[pscustomobject]]::new()
        foreach ($t in $targets) {
            $removeRoot = $false
            if (Test-Path -LiteralPath $t.ModuleRoot -PathType Container) {
                $removeRoot = & $Approve $t.ModuleRoot "Remove all PSAwake versions [$($t.Edition)]"
                if (-not $removeRoot -and -not $IsWhatIf) { continue }
            }
            if ($removeRoot -and -not $IsWhatIf) {
                # Check only modules loaded from the approved edition/scope, before changing any files.
                $rootPrefix = $t.ModuleRoot + [System.IO.Path]::DirectorySeparatorChar
                $loadedTargets = @(Get-Module -Name PSAwake | Where-Object {
                        $_.ModuleBase.StartsWith($rootPrefix, [System.StringComparison]::OrdinalIgnoreCase)
                    })
                $deferRemoval = $false
                foreach ($loadedTarget in $loadedTargets) {
                    try {
                        # Invoke this module's export, not a command from a different edition or version.
                        $statusCommand = $loadedTarget.ExportedFunctions['Get-AwakeStatus']
                        $active = if ($null -ne $statusCommand) { & $statusCommand -Quiet -ErrorAction Stop } else { $null }
                        $deferRemoval = $active -isnot [bool] -or $active
                    }
                    catch {
                        $deferRemoval = $true
                    }
                    if ($deferRemoval) { break }
                }
                if ($deferRemoval) {
                    Write-Warning -WarningAction Continue -Message "Uninstall deferred [$($t.Edition)]: the loaded module may own a wake request or its status could not be checked. Retry from a fresh PowerShell session after the wake workload finishes."
                    continue
                }

                Remove-Item -LiteralPath $t.ModuleRoot -Recurse -Force -Confirm:$false
                Write-Information "Removed $($t.ModuleRoot)" -InformationAction Continue
                if ($loadedTargets.Count -gt 0) {
                    Remove-Module -ModuleInfo $loadedTargets -Force -Confirm:$false
                    if (-not (Get-Module -Name PSAwake) -and (Get-TypeData -TypeName 'PSAwake.Status')) {
                        Remove-TypeData -TypeName 'PSAwake.Status' -Confirm:$false
                    }
                }
            }
            if ($Scope -eq 'CurrentUser') { $profileTargets.Add($t) }
        }

        # Complete approved module removals before any optional profile edits.
        foreach ($t in $profileTargets) {
            try {
                if ((Test-Path -LiteralPath $t.Profile -PathType Leaf) -and
                    (& $Approve $t.Profile 'Remove PSAwake prompt block if present') -and -not $IsWhatIf) {
                    $null = Update-AwakeInstallerProfile -Path $t.Profile -Remove
                }
            }
            catch {
                Write-Warning -WarningAction Continue -Message "Profile cleanup [$($t.Edition)] failed: $($t.Profile). $($_.Exception.Message)"
            }
        }
        return
    }

    $installedTargets = [System.Collections.Generic.List[pscustomobject]]::new()
    foreach ($t in $targets) {
        if ((& $Approve $t.VersionDir "Install PSAwake v$moduleVersion [$($t.Edition)]") -and -not $IsWhatIf) {
            $stageId   = [guid]::NewGuid().ToString('N')
            $stageDir  = Join-Path $t.ModuleRoot ".staging-$moduleVersion-$stageId"
            $backupDir = Join-Path $t.ModuleRoot ".backup-$moduleVersion-$stageId"

            try {
                [void](New-Item -Path $t.ModuleRoot -ItemType Directory -Force -Confirm:$false)
                [void](New-Item -Path $stageDir -ItemType Directory -Force -Confirm:$false)

                foreach ($fileName in $files.Keys) {
                    $entry      = $files[$fileName]
                    $destFile   = Join-Path $stageDir $fileName
                    $destParent = Split-Path -Path $destFile -Parent
                    if ($destParent -and -not (Test-Path -LiteralPath $destParent)) {
                        [void](New-Item -Path $destParent -ItemType Directory -Force -Confirm:$false)
                    }
                    $normalized = ($entry.Content -replace "\r?\n", "`r`n").TrimEnd() + "`r`n"

                    [System.IO.File]::WriteAllText($destFile, $normalized, $utf8Bom)

                    $shaAlg = [System.Security.Cryptography.SHA256]::Create()
                    try {
                        $fileBytes = [System.IO.File]::ReadAllBytes($destFile)
                        $actualHash = ([System.BitConverter]::ToString($shaAlg.ComputeHash($fileBytes))).Replace('-', '')
                    }
                    finally {
                        $shaAlg.Dispose()
                    }
                    if ($actualHash -ne $entry.Sha256) {
                        throw "SHA-256 integrity mismatch for '$destFile'. Expected $($entry.Sha256), got $actualHash."
                    }
                }

                $manifestCheck = Test-ModuleManifest -Path (Join-Path $stageDir 'PSAwake.psd1') -ErrorAction Stop

                $hadExisting = Test-Path -LiteralPath $t.VersionDir
                if ($hadExisting) {
                    if (-not (Test-Path -LiteralPath $t.VersionDir -PathType Container)) {
                        throw "The PSAwake version path is not a directory: $($t.VersionDir)"
                    }
                    Rename-Item -LiteralPath $t.VersionDir -NewName ([IO.Path]::GetFileName($backupDir)) -Force -Confirm:$false -ErrorAction Stop
                }

                try {
                    Invoke-AwakeStageActivation -StageDir $stageDir -VersionDir $t.VersionDir
                }
                catch {
                    $activationError = $_
                    if ($hadExisting) {
                        try {
                            Rename-Item -LiteralPath $backupDir -NewName $moduleVersion -Force -Confirm:$false -ErrorAction Stop
                        }
                        catch {
                            $message = "PSAwake activation failed for '$($t.VersionDir)': $($activationError.Exception.Message)"
                            $message += " Rollback failed: $($_.Exception.Message). Backup path: '$backupDir'."
                            throw [System.InvalidOperationException]::new($message, $activationError.Exception)
                        }
                    }
                    throw
                }

                if ($hadExisting -and (Test-Path -LiteralPath $backupDir)) {
                    Remove-Item -LiteralPath $backupDir -Recurse -Force -Confirm:$false -ErrorAction SilentlyContinue
                }

                $installedTargets.Add($t)
                Write-Information "Installed & verified $($manifestCheck.Name) v$($manifestCheck.Version) [SHA-256 OK] -> $($t.VersionDir)" -InformationAction Continue
            }
            catch {
                if (Test-Path -LiteralPath $stageDir) {
                    Remove-Item -LiteralPath $stageDir -Recurse -Force -Confirm:$false -ErrorAction SilentlyContinue
                }
                Write-Warning -WarningAction Continue -Message "Module installation failed [$($t.Edition)]: $($t.VersionDir). Previously activated editions remain installed; no profile edits or automatic import were attempted."
                throw
            }
        }
        elseif (-not $IsWhatIf) {
            Write-Information "Skipped module installation [$($t.Edition)]: $($t.VersionDir)" -InformationAction Continue
        }
    }

    # Optional profile edits must not interrupt module installation for another edition.
    if ($AddPromptBadge -and $Scope -eq 'CurrentUser') {
        foreach ($t in $targets) {
            if ($IsWhatIf) {
                $null = & $Approve $t.Profile "Configure PSAwake prompt indicator [$($t.Edition)]"
                continue
            }
            if (-not $installedTargets.Contains($t) -or -not (& $Approve $t.Profile "Configure PSAwake prompt indicator [$($t.Edition)]")) {
                Write-Information "Skipped profile [$($t.Edition)]: $($t.Profile)" -InformationAction Continue
                continue
            }
            try {
                $profileResult = Update-AwakeInstallerProfile -Path $t.Profile
                Write-Information "Profile [$($t.Edition)] ${profileResult}: $($t.Profile)" -InformationAction Continue
            }
            catch {
                Write-Warning -WarningAction Continue -Message "Profile [$($t.Edition)] failed: $($t.Profile). Module files remain installed. $($_.Exception.Message)"
            }
        }
    }

    if (-not $IsWhatIf -and -not $NoImport -and $installedTargets.Count -gt 0) {
        $preferredTarget = $installedTargets[0]
        foreach ($t in $installedTargets) {
            if (($PSEdition -eq 'Core' -and $t.Edition -like 'Core*') -or
                ($PSEdition -ne 'Core' -and $t.Edition -like 'Desktop*')) {
                $preferredTarget = $t
                break
            }
        }

        $installedManifest = Join-Path -Path $preferredTarget.VersionDir -ChildPath 'PSAwake.psd1'
        $loadedModules = @(Get-Module -Name PSAwake)
        foreach ($loadedModule in $loadedModules) {
            try {
                $active = & $loadedModule { Get-AwakeStatus -Quiet -ErrorAction Stop }
            }
            catch {
                Write-Warning -WarningAction Continue -Message 'PSAwake files were installed but automatic import was deferred: could not check the loaded module. Import the new version in a fresh PowerShell session.'
                return
            }
            if ($active -isnot [bool] -or $active) {
                Write-Warning -WarningAction Continue -Message 'PSAwake files were installed but automatic import was deferred: the loaded module may own a wake request. Import the new version in a fresh PowerShell session.'
                return
            }
        }
        Remove-Module -Name PSAwake -Force -Confirm:$false -ErrorAction SilentlyContinue
        if (Get-TypeData -TypeName 'PSAwake.Status') {
            Remove-TypeData -TypeName 'PSAwake.Status' -Confirm:$false -ErrorAction SilentlyContinue
        }

        Import-Module -Name $installedManifest -Force
        Get-AwakeStatus
    }

} -Edition $Edition -Scope $Scope -DocumentsRoot $DocumentsRoot -AddPromptBadge ([bool]$AddPromptBadge) -NoImport ([bool]$NoImport) -Uninstall ([bool]$Uninstall) -CallerCmdlet $PSCmdlet -IsWhatIf ([bool]$WhatIfPreference)
'@

$compiledScript = $installerTemplate.
Replace('__MODULE_VERSION__', $version).
Replace('__EMBEDDED_PAYLOADS__', $payloadEntries.ToString())

$compiledNormalized = ($compiledScript -replace "\r?\n", "`r`n").TrimEnd() + "`r`n"

# 4. AST-validate the generated installer before writing to disk
$outTokens = $null
$outErrors = $null
$null = [System.Management.Automation.Language.Parser]::ParseInput(
    $compiledNormalized,
    [ref]$outTokens,
    [ref]$outErrors
)
if ($outErrors.Count -gt 0) {
    throw "Generated installer failed PowerShell AST validation: $($outErrors[0].Message)"
}

$outDir = [System.IO.Path]::GetDirectoryName($OutputPath)
if ($outDir) {
    [void][System.IO.Directory]::CreateDirectory($outDir)
}

[System.IO.File]::WriteAllText($OutputPath, $compiledNormalized, $utf8Bom)
$installerFile = Get-Item -LiteralPath $OutputPath
$outSha256 = [System.Security.Cryptography.SHA256]::Create()
try {
    $outBytes = [System.IO.File]::ReadAllBytes($installerFile.FullName)
    $installerHash = ([System.BitConverter]::ToString($outSha256.ComputeHash($outBytes))).Replace('-', '')
}
finally {
    $outSha256.Dispose()
}

Write-Information "Built $($installerFile.FullName) (v$version | SHA-256: $installerHash)" -InformationAction Continue
return $installerFile
