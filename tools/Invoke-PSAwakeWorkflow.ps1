#Requires -Version 5.1
<#
.SYNOPSIS
    Optionally assist with the PSAwake guided issue, commit, draft PR, and release workflow.
.DESCRIPTION
    Run from the checkout root with Git available. Plan is local and read-only.
    GitHub actions use authenticated gh; Guide delegates to the interactive helper.
    Issue, PR, and release metadata writes require a matching preview hash.
    No action replaces a governance or release gate.
.PARAMETER Action
    Select the workflow step. Defaults to Plan; use Guide for interactive checkpoints.
.PARAMETER Repository
    Explicit GitHub.com OWNER/REPO for remote actions; Guide can infer it from Remote.
.PARAMETER Base
    Draft pull request base branch (main or master).
.PARAMETER Remote
    Named Git push remote, origin by default.
.PARAMETER ExpectedHead
    Reviewed 40-character commit ID for push, draft PR, or release rehearsal.
.PARAMETER ExpectedBranch
    Optional branch name from Plan; stop when the checked-out branch differs.
.PARAMETER PlanId
    Index and HEAD snapshot from Plan, required for Commit.
.PARAMETER MessageFile
    Reviewed UTF-8 commit message file for Commit.
.PARAMETER Title
    Reviewed single-line issue or draft PR title.
.PARAMETER SummaryFile
    UTF-8 draft PR summary prose or bullets, without template headings or checklist state.
.PARAMETER IssueBodyFile
    UTF-8 body containing the required feature issue template sections.
.PARAMETER Query
    Keywords for FindIssues.
.PARAMETER Preview
    Return the exact reviewed issue, draft PR, or release metadata without writing it.
.PARAMETER ApprovalHash
    Hash returned by Preview; repeat the same inputs after reviewing the result.
.PARAMETER GuidePhase
    Feature, ReleasePrep, or Rehearsal; used only by Guide.
.PARAMETER Version
    New X.Y.Z version for PrepareRelease.
.PARAMETER ReleaseDate
    Release date (yyyy-MM-dd) for PrepareRelease.
.PARAMETER ReleaseNotes
    Single-line manifest summary, without version prefix, for PrepareRelease.
.PARAMETER IssueNumber
    Optional issue number(s) to reference or close from a draft PR.
.PARAMETER IssueRelation
    Refs (default), Closes, or Resolves for the related issue(s).
.PARAMETER Tag
    Candidate tag for a verification-only rehearsal, matching the committed manifest version.
.EXAMPLE
    .\tools\Invoke-PSAwakeWorkflow.ps1 -Action Plan
.EXAMPLE
    .\tools\Invoke-PSAwakeWorkflow.ps1 -Action Guide -GuidePhase Feature
.LINK
    docs/governance/contributor-workflow.md
#>
[CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'Medium')]
param(
    [ValidateSet('Plan', 'Status', 'Commit', 'PushBranch', 'OpenDraftPR', 'FindIssues', 'OpenIssue', 'PrepareRelease', 'ReleaseStatus', 'RehearseRelease', 'Guide')]
    [string]$Action = 'Plan',

    [ValidatePattern('^[a-zA-Z0-9-]+/[a-zA-Z0-9_.-]+$')]
    [string]$Repository,

    [ValidateSet('main', 'master')]
    [string]$Base = 'main',

    [ValidatePattern('^[a-zA-Z0-9][a-zA-Z0-9_.-]*$')]
    [string]$Remote = 'origin',

    [ValidatePattern('^[a-f0-9]{40}$')]
    [string]$ExpectedHead,
    [string]$ExpectedBranch,

    [ValidatePattern('^[a-fA-F0-9]{64}$')]
    [string]$PlanId,

    [string]$MessageFile,
    [string]$Title,
    [string]$SummaryFile,
    [string]$IssueBodyFile,
    [ValidateLength(1, 150)]
    [string]$Query,
    [switch]$Preview,
    [ValidatePattern('^[a-fA-F0-9]{64}$')]
    [string]$ApprovalHash,

    [ValidateSet('Feature', 'ReleasePrep', 'Rehearsal')]
    [string]$GuidePhase = 'Feature',
    [ValidatePattern('^(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)$')]
    [string]$Version,
    [ValidatePattern('^[0-9]{4}-[0-9]{2}-[0-9]{2}$')]
    [string]$ReleaseDate,
    [ValidateLength(1, 400)]
    [string]$ReleaseNotes,

    [ValidateRange(1, 2147483647)]
    [int[]]$IssueNumber,

    [ValidateSet('Refs', 'Closes', 'Resolves')]
    [string]$IssueRelation = 'Refs',

    [ValidatePattern('^v(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)(?:-[0-9A-Za-z-]+(?:\.[0-9A-Za-z-]+)*)?$')]
    [string]$Tag
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
Set-Variable -Name PSNativeCommandUseErrorActionPreference -Value $false -Scope Local -WhatIf:$false

function Invoke-WorkflowGit {
    [CmdletBinding()]
    [OutputType([string])]
    param([string[]]$ArgumentList)
    $resultLines = & git --no-optional-locks @ArgumentList
    if ($LASTEXITCODE -ne 0) { throw "Git operation '$($ArgumentList[0])' failed (exit $LASTEXITCODE)." }
    $resultLines
}

function Invoke-WorkflowApi {
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([string]$Endpoint, [hashtable]$Payload, [switch]$Search)
    $nativeArgs = @('api', '--hostname', 'github.com', '-H', 'X-GitHub-Api-Version: 2022-11-28')
    $path = $null
    try {
        if ($null -ne $Payload) {
            $path = Join-Path -Path ([System.IO.Path]::GetTempPath()) -ChildPath ('psawake-gh-{0}.json' -f [guid]::NewGuid())
            $json = $Payload | ConvertTo-Json -Depth 8 -Compress
            [System.IO.File]::WriteAllText($path, $json, [System.Text.UTF8Encoding]::new($false))
            $nativeArgs += @('--method', 'POST', '--input', $path)
        }
        $nativeArgs += if ($Search) { $Endpoint } else { "repos/$Repository/$Endpoint" }
        $lines = & gh @nativeArgs
        if ($LASTEXITCODE -ne 0) { throw "GitHub API request failed (exit $LASTEXITCODE)." }
        if ($null -ne $lines) { ($lines -join "`n") | ConvertFrom-Json }
    }
    finally {
        if ($null -ne $path) { Remove-Item -LiteralPath $path -Force -ErrorAction SilentlyContinue }
    }
}

function Get-WorkflowSnapshot {
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param()

    $branchName = Invoke-WorkflowGit -ArgumentList @('rev-parse', '--abbrev-ref', 'HEAD')
    $headSha = Invoke-WorkflowGit -ArgumentList @('rev-parse', 'HEAD')
    $index = @(Invoke-WorkflowGit -ArgumentList @('ls-files', '--stage'))
    $inputBytes = [System.Text.Encoding]::UTF8.GetBytes((@($branchName, $headSha) + $index) -join "`n")
    $hash = [System.Security.Cryptography.SHA256]::Create()
    try { $indexId = [System.BitConverter]::ToString($hash.ComputeHash($inputBytes)).Replace('-', '') }
    finally { $hash.Dispose() }
    $staged = @(Invoke-WorkflowGit -ArgumentList @('diff', '--cached', '--name-status'))
    [PSCustomObject]@{
        Branch = $branchName
        Head   = $headSha
        Tree   = Invoke-WorkflowGit -ArgumentList @('rev-parse', 'HEAD^{tree}')
        PlanId = $indexId
        Staged = $staged
        Status = @(Invoke-WorkflowGit -ArgumentList @('status', '--porcelain=v1'))
    }
}

function Read-WorkflowText {
    [CmdletBinding()]
    [OutputType([string])]
    param([string]$Path)
    if ([string]::IsNullOrWhiteSpace($Path)) { throw 'Supply a reviewed text file.' }
    $item = Get-Item -LiteralPath $Path
    if ($item -isnot [System.IO.FileInfo] -or $item.Length -gt 60000) { throw 'Expected a text file no larger than 60 KB.' }
    $text = [System.IO.File]::ReadAllText($item.FullName, [System.Text.UTF8Encoding]::new($false, $true))
    if ([string]::IsNullOrWhiteSpace($text) -or $text.Contains([string][char]0)) { throw 'Expected nonempty text without NUL.' }
    $text.Trim()
}

function Get-RemoteBranchSha {
    [CmdletBinding()]
    [OutputType([string])]
    param([string]$BranchName)
    $encoded = [uri]::EscapeDataString($BranchName)
    (Invoke-WorkflowApi -Endpoint "git/ref/heads/$encoded").object.sha
}

function Get-OpenWorkflowPr {
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([string]$BranchName)
    $owner = ($Repository -split '/', 2)[0]
    $headQuery = [uri]::EscapeDataString("${owner}:$BranchName")
    $response = Invoke-WorkflowApi -Endpoint "pulls?state=open&base=$Base&head=$headQuery&per_page=100"
    $pullRequests = @(
        foreach ($entry in $response) {
            if ($null -ne $entry.head.repo -and $entry.head.repo.full_name -eq $Repository -and
                $entry.head.ref -ceq $BranchName -and $entry.base.ref -ceq $Base) {
                $entry
            }
        }
    )
    if ($pullRequests.Count -gt 1) { throw 'Multiple matching pull requests. Inspect GitHub before continuing.' }
    if ($pullRequests.Count -eq 1) { $pullRequests[0] }
}

function Get-WorkflowApprovalHash {
    [CmdletBinding()]
    [OutputType([string])]
    param([object]$Value)
    $json = ConvertTo-Json -InputObject $Value -Depth 12 -Compress
    $hash = [System.Security.Cryptography.SHA256]::Create()
    try {
        [System.BitConverter]::ToString($hash.ComputeHash([System.Text.Encoding]::UTF8.GetBytes($json))).Replace('-', '')
    }
    finally { $hash.Dispose() }
}

function Confirm-WorkflowDraft {
    [CmdletBinding()]
    [OutputType([void])]
    param(
        [string]$ActualHash,
        [string]$ProvidedHash
    )

    if ([string]::IsNullOrEmpty($ProvidedHash) -or $ActualHash -ine $ProvidedHash) {
        throw 'Approval is absent or stale. Preview again and approve the exact destination and contents.'
    }
}

function Get-WorkflowIssueMatch {
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([string]$SearchText)
    $words = ($SearchText -replace '[^\p{L}\p{Nd} -]', ' ').Trim()
    if ([string]::IsNullOrWhiteSpace($words)) { throw 'Enter words to search for related issues.' }
    $encoded = [uri]::EscapeDataString("repo:$Repository is:issue in:title,body $words")
    $response = Invoke-WorkflowApi -Endpoint "search/issues?q=$encoded&per_page=15" -Search
    if ($response.incomplete_results) { throw 'GitHub reported an incomplete issue search. Review Issues before creating one.' }
    $response.items | Select-Object -Property number, title, state, html_url
}

function Get-ExactWorkflowIssue {
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([string]$IssueTitle, [string]$IssueBody)
    $recent = Invoke-WorkflowApi -Endpoint 'issues?state=all&sort=created&direction=desc&per_page=100'
    foreach ($entry in $recent) {
        if (-not $entry.PSObject.Properties['pull_request'] -and $entry.title -ceq $IssueTitle -and
            (([string]$entry.body -replace '\r\n?', "`n").Trim()) -ceq $IssueBody) {
            $entry
        }
    }
}

function Get-ReleaseMetadataPlan {
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [object]$Snapshot,
        [string]$Version,
        [string]$ReleaseDate,
        [string]$ReleaseNotes
    )
    if ($Snapshot.Status.Count -ne 0) { throw 'Use a clean release-prep branch before generating metadata changes.' }
    if (-not $Version -or -not $ReleaseDate -or [string]::IsNullOrWhiteSpace($ReleaseNotes) -or $ReleaseNotes -match '[\x00-\x1f\x7f]') {
        throw 'Supply a version, an ISO release date, and a one-line summary.'
    }
    $culture = [System.Globalization.CultureInfo]::InvariantCulture
    $null = [datetime]::ParseExact($ReleaseDate, 'yyyy-MM-dd', $culture)
    # Single-line metadata and the canonical Keep a Changelog layout only; fall back to a manual edit on drift.
    $manifestPath = Join-Path -Path $workRoot -ChildPath 'PSAwake.psd1'
    $changePath = Join-Path -Path $workRoot -ChildPath 'CHANGELOG.md'
    $manifest = [System.IO.File]::ReadAllText($manifestPath)
    $changelog = [System.IO.File]::ReadAllText($changePath)
    $verPattern = [regex]"(?m)^([ \t]*ModuleVersion[ \t]*=[ \t]*)'([0-9]+\.[0-9]+\.[0-9]+)'(?=\r?$)"
    $notesPattern = [regex]"(?m)^([ \t]*ReleaseNotes[ \t]*=[ \t]*)'(?:''|[^'\r\n])*'(?=\r?$)"
    if ($verPattern.Matches($manifest).Count -ne 1 -or $notesPattern.Matches($manifest).Count -ne 1) {
        throw 'Manifest layout changed. Edit release metadata manually.'
    }
    $priorVersion = $verPattern.Match($manifest).Groups[2].Value
    if ([version]$Version -le [version]$priorVersion) { throw 'Choose a version newer than the manifest version.' }
    $headingPattern = '(?m)^## \[Unreleased\][ \t]*\r?\n'
    $heading = [regex]::Match($changelog, $headingPattern)
    $nextHeading = [regex]::Match($changelog, '(?m)^## \[' + [regex]::Escape($priorVersion) + '\][ \t]+-[ \t]+[^\r\n]+')
    $afterHeading = $heading.Index + $heading.Length
    if (-not $heading.Success -or -not $nextHeading.Success -or $nextHeading.Index -le $afterHeading -or
        [regex]::IsMatch($changelog, '(?m)^(?:## )?\[' + [regex]::Escape($Version) + '\]')) {
        throw 'Unexpected changelog layout or target version already present. Edit manually.'
    }
    $entries = $changelog.Substring($afterHeading, $nextHeading.Index - $afterHeading)
    if ($entries -notmatch '(?m)^[-*] \S' -or $entries -match '(?m)^## ') { throw 'Expected nonempty Unreleased bullets, before the current release.' }
    $linkPattern = [regex]('(?m)^\[Unreleased\]: (https://github\.com/[A-Za-z0-9-]+/[A-Za-z0-9_.-]+/compare/)v' +
        [regex]::Escape($priorVersion) + '\.\.\.HEAD(?=\r?$)')
    if ($linkPattern.Matches($changelog).Count -ne 1) { throw 'Unexpected changelog comparison link. Edit manually.' }
    $link = $linkPattern.Match($changelog)
    if ($link.Index -lt $nextHeading.Index) { throw 'Expected changelog comparison links at the end.' }
    $eol = if ($changelog.Contains("`r`n")) { "`r`n" } else { "`n" }
    $notesValue = "v${Version}: $($ReleaseNotes.Trim())".Replace("'", "''")
    $manifestNew = $verPattern.Replace($manifest, [System.Text.RegularExpressions.MatchEvaluator]{ param($m) $m.Groups[1].Value + "'$Version'" }, 1)
    $manifestNew = $notesPattern.Replace($manifestNew, [System.Text.RegularExpressions.MatchEvaluator]{ param($m) $m.Groups[1].Value + "'$notesValue'" }, 1)
    $links = "[Unreleased]: $($link.Groups[1].Value)v$Version...HEAD$eol[$Version]: $($link.Groups[1].Value)v$priorVersion...v$Version"
    $changeNew = $changelog.Remove($link.Index, $link.Length).Insert($link.Index, $links)
    $changeNew = $changeNew.Insert($afterHeading, "${eol}## [$Version] - $ReleaseDate$eol")
    $reviewHash = Get-WorkflowApprovalHash -Value @('ReleaseMetadata', $Snapshot.PlanId, $manifest, $manifestNew, $changelog, $changeNew)
    [PSCustomObject]@{
        ManifestPath = $manifestPath; Manifest = $manifest; ManifestNew = $manifestNew
        ChangePath = $changePath; Change = $changelog; ChangeNew = $changeNew
        Review = [PSCustomObject]@{
            Action = 'ReleaseMetadataPreview'; Branch = $Snapshot.Branch; Head = $Snapshot.Head
            OldVersion = $priorVersion; Version = $Version; ReleaseNotes = "v${Version}: $($ReleaseNotes.Trim())"
            Entry = "## [$Version] - $ReleaseDate$entries"; ComparisonLinks = $links; ApprovalHash = $reviewHash
        }
    }
}

$workRoot = [System.IO.Path]::GetFullPath((Join-Path -Path $PSScriptRoot -ChildPath '..'))
if ((Get-Location).Path -ne $workRoot) { throw 'Run this helper from the root of its checkout.' }
$snapshot = Get-WorkflowSnapshot
if ($Action -eq 'Plan') { $snapshot; return }

if ($Action -eq 'Guide') {
    if ($WhatIfPreference) {
        $snapshot
        return
    }
    $guide = Join-Path -Path $PSScriptRoot -ChildPath 'Invoke-PSAwakeWorkflowGuide.ps1'
    & $guide -Repository $Repository -Remote $Remote -Base $Base -Phase $GuidePhase
    return
}
if ($Preview -and $Action -notin @('OpenIssue', 'OpenDraftPR', 'PrepareRelease')) {
    throw 'Preview is supported only by OpenIssue, OpenDraftPR, and PrepareRelease.'
}

if ($ExpectedBranch -and $snapshot.Branch -cne $ExpectedBranch) { throw 'The checked-out branch changed; review a new plan.' }
if ($snapshot.Branch -eq 'HEAD') { throw 'Check out a named branch before using this action.' }
if ($Action -notin @('Status', 'FindIssues', 'OpenIssue', 'ReleaseStatus', 'RehearseRelease') -and $snapshot.Branch -in @('main', 'master')) {
    throw 'Use a feature branch for commits, branch pushes, and draft PRs.'
}

if ($Action -eq 'Commit') {
    if (-not $PlanId -or $snapshot.PlanId -ne $PlanId -or $snapshot.Staged.Count -eq 0) {
        throw 'Nothing staged or the plan is stale. Run Plan and review git diff --cached.'
    }
    foreach ($statePath in @('MERGE_HEAD', 'CHERRY_PICK_HEAD', 'REVERT_HEAD', 'rebase-apply', 'rebase-merge', 'sequencer')) {
        $stateFile = Invoke-WorkflowGit -ArgumentList @('rev-parse', '--git-path', $statePath)
        if (Test-Path -LiteralPath $stateFile) { throw 'Complete the in-progress Git operation manually.' }
    }
    $message = Read-WorkflowText -Path $MessageFile
    if ($PSCmdlet.ShouldProcess($snapshot.Branch, 'Commit the reviewed staged index')) {
        $current = Get-WorkflowSnapshot
        if ($current.PlanId -ne $PlanId) { throw 'The index or HEAD changed; make a new plan.' }
        $temp = Join-Path -Path ([System.IO.Path]::GetTempPath()) -ChildPath ('psawake-commit-{0}.txt' -f [guid]::NewGuid())
        try {
            [System.IO.File]::WriteAllText($temp, $message + "`n", [System.Text.UTF8Encoding]::new($false))
            Invoke-WorkflowGit -ArgumentList @('commit', "--file=$temp", '--cleanup=verbatim')
        }
        finally { Remove-Item -LiteralPath $temp -Force -ErrorAction SilentlyContinue }
    }
    return
}

if ($Action -eq 'PrepareRelease') {
    $metadataArgs = @{
        Version      = $Version
        ReleaseDate  = $ReleaseDate
        ReleaseNotes = $ReleaseNotes
    }
    $metadata = Get-ReleaseMetadataPlan @metadataArgs -Snapshot $snapshot
    if ($Preview) { $metadata.Review; return }
    Confirm-WorkflowDraft -ActualHash $metadata.Review.ApprovalHash -ProvidedHash $ApprovalHash
    if ($PSCmdlet.ShouldProcess($snapshot.Branch, "Apply reviewed release metadata for v$Version")) {
        $current = Get-ReleaseMetadataPlan @metadataArgs -Snapshot (Get-WorkflowSnapshot)
        Confirm-WorkflowDraft -ActualHash $current.Review.ApprovalHash -ProvidedHash $ApprovalHash
        $encoding = [System.Text.UTF8Encoding]::new($false)
        $restoreFiles = [System.Collections.Generic.List[hashtable]]::new()
        try {
            $restoreFiles.Add(@{ Path = $current.ManifestPath; Text = $current.Manifest })
            [System.IO.File]::WriteAllText($current.ManifestPath, $current.ManifestNew, $encoding)
            $restoreFiles.Add(@{ Path = $current.ChangePath; Text = $current.Change })
            [System.IO.File]::WriteAllText($current.ChangePath, $current.ChangeNew, $encoding)
        }
        catch {
            foreach ($file in $restoreFiles) {
                try { [System.IO.File]::WriteAllText($file.Path, $file.Text, $encoding) }
                catch { Write-Warning -Message "Could not restore '$($file.Path)'. Review the Git diff before retrying." -WarningAction Continue }
            }
            throw
        }
        $current.Review
    }
    return
}

if (-not $Repository) { throw 'Supply -Repository OWNER/REPO explicitly.' }
if ($Action -notin @('Status', 'FindIssues', 'OpenIssue', 'ReleaseStatus') -and (-not $ExpectedHead -or $snapshot.Head -cne $ExpectedHead)) {
    throw 'Supply the reviewed -ExpectedHead from Plan; the current HEAD must match.'
}

if ($Action -eq 'PushBranch') {
    $pushUrls = @(Invoke-WorkflowGit -ArgumentList @('remote', 'get-url', '--push', '--all', $Remote))
    $targetPattern = '^(?:https://github\.com/|git@github\.com:|ssh://git@github\.com/)' + [regex]::Escape($Repository) + '(?:\.git)?/?$'
    if ($pushUrls.Count -ne 1 -or $pushUrls[0] -notmatch $targetPattern) {
        throw 'The named remote must have exactly one push URL matching -Repository on GitHub.com.'
    }
    if ($PSCmdlet.ShouldProcess("$Repository/$($snapshot.Branch)", "Push commit $ExpectedHead without tags")) {
        Invoke-WorkflowGit -ArgumentList @('push', '--no-follow-tags', $Remote, "${ExpectedHead}:refs/heads/$($snapshot.Branch)")
    }
    return
}

if (-not (Get-Command -Name gh -CommandType Application -ErrorAction SilentlyContinue)) {
    throw 'This optional GitHub action needs gh. The equivalent GitHub web workflow is documented in CONTRIBUTING.md.'
}

if ($Action -eq 'FindIssues') {
    Get-WorkflowIssueMatch -SearchText $Query
    return
}

if ($Action -eq 'OpenIssue') {
    if ([string]::IsNullOrWhiteSpace($Title) -or $Title.Length -gt 256 -or $Title -match '[\x00-\x1f\x7f]') {
        throw 'Supply a reviewed, single-line feature issue title (maximum 256 characters).'
    }
    $issueTitle = $Title.Trim()
    if (-not $issueTitle.StartsWith('[Feature]: ', [System.StringComparison]::Ordinal)) {
        $issueTitle = '[Feature]: ' + $issueTitle
    }
    if ($issueTitle.Length -gt 256) { throw 'Feature title is too long after adding the prefix.' }
    $issueBody = (Read-WorkflowText -Path $IssueBodyFile) -replace '\r\n?', "`n"
    $sections = @([regex]::Matches($issueBody, '(?m)^## .+$') | ForEach-Object { $_.Value })
    $expectedSections = '## Problem / Use Case|## Proposed Solution|## Alternatives Considered'
    if (($sections -join '|') -cne $expectedSections -or $issueBody -match '[\x00-\x08\x0b-\x1f\x7f]' -or
        $issueBody -notmatch '(?ms)\A## Problem / Use Case\s+\S.+?^## Proposed Solution\s+\S.+?^## Alternatives Considered\s+\S') {
        throw 'Use the completed feature-request template with text in each section. Report vulnerabilities privately.'
    }
    $previewItem = [PSCustomObject]@{
        Action = 'IssuePreview'; Repository = $Repository; Title = $issueTitle; Body = $issueBody; Label = 'enhancement'
        ApprovalHash = Get-WorkflowApprovalHash -Value @('OpenIssue', $Repository, $issueTitle, $issueBody, 'enhancement')
    }
    if ($Preview) { $previewItem; return }
    Confirm-WorkflowDraft -ActualHash $previewItem.ApprovalHash -ProvidedHash $ApprovalHash
    if ($PSCmdlet.ShouldProcess($Repository, "Post reviewed feature issue '$issueTitle'")) {
        $existing = @(Get-ExactWorkflowIssue -IssueTitle $issueTitle -IssueBody $issueBody)
        if ($existing.Count -gt 1) { throw 'Multiple exact issues found. Select one in GitHub.' }
        if ($existing.Count -eq 1) {
            [PSCustomObject]@{ Action = 'ExistingIssue'; Number = $existing[0].number; Url = $existing[0].html_url }
            return
        }
        try {
            $createdIssue = Invoke-WorkflowApi -Endpoint 'issues' -Payload @{ title = $issueTitle; body = $issueBody; labels = @('enhancement') }
        }
        catch { throw 'Issue creation was not confirmed. Check recent issues before retrying; the request may have succeeded.' }
        [PSCustomObject]@{ Action = 'IssueCreated'; Number = $createdIssue.number; Url = $createdIssue.html_url }
    }
    return
}

if ($Action -eq 'Status') {
    $prior = Get-OpenWorkflowPr -BranchName $snapshot.Branch
    if ($null -eq $prior) {
        [PSCustomObject]@{ Branch = $snapshot.Branch; Head = $snapshot.Head; OpenPR = $false }
        return
    }
    $details = & gh pr view $prior.number --repo "github.com/$Repository" --json 'number,url,isDraft,headRefOid,reviewDecision,mergeStateStatus,statusCheckRollup'
    if ($LASTEXITCODE -ne 0) { throw 'GitHub PR status could not be read.' }
    $status = ($details -join "`n") | ConvertFrom-Json
    [PSCustomObject]@{ LocalHead = $snapshot.Head; CurrentHeadMatches = $snapshot.Head -ceq $status.headRefOid; PullRequest = $status }
    return
}

if ($Action -eq 'OpenDraftPR') {
    $prior = Get-OpenWorkflowPr -BranchName $snapshot.Branch
    if ((Get-RemoteBranchSha -BranchName $snapshot.Branch) -cne $ExpectedHead) {
        throw 'The remote branch does not match the reviewed commit. No PR was changed.'
    }
    if ($null -ne $prior) {
        if ($prior.head.sha -cne $ExpectedHead) { throw 'The existing PR head is stale. Inspect it in GitHub.' }
        [PSCustomObject]@{ Action = 'ExistingPR'; Number = $prior.number; Url = $prior.html_url }
        return
    }
    if ([string]::IsNullOrWhiteSpace($Title) -or $Title.Length -gt 256 -or $Title -match '[\x00-\x1f]') {
        throw 'Supply a reviewed, single-line -Title (maximum 256 characters).'
    }
    $summary = Read-WorkflowText -Path $SummaryFile
    if ($summary -match '(?im)^\s*#{1,6}\s|\[[xX]\]|<!--|\b(?:clos(?:e|es|ed)|fix(?:es|ed)?|resolv(?:e|es|ed))\s*:?\s+(?:[\w.-]+/[\w.-]+#|#|https?://)') {
        throw 'Use only summary prose or bullets. Supply issue links separately and do not set checklist items.'
    }
    $template = (Invoke-WorkflowGit -ArgumentList @('show', "${ExpectedHead}:.github/pull_request_template.md")) -join "`n"
    $summaryLine = 'Briefly describe what this PR changes and why.'
    if (-not $template.Contains($summaryLine) -or -not $template.Contains("`nCloses #`n")) {
        throw 'PR template placeholders changed. Use the GitHub web form or update the helper.'
    }
    $related = 'N/A'
    if ($IssueNumber) {
        $seenIssues = [System.Collections.Generic.HashSet[int]]::new()
        $relatedItems = [System.Collections.Generic.List[string]]::new()
        foreach ($num in $IssueNumber) {
            if (-not $seenIssues.Add($num)) { continue }
            $issue = Invoke-WorkflowApi -Endpoint "issues/$num"
            if ($issue.PSObject.Properties['pull_request']) { throw "The related number #$num is a PR, not an issue." }
            $relatedItems.Add("$IssueRelation #$num")
        }
        $related = $relatedItems -join ', '
    }
    $body = $template.Replace("`nCloses #`n", "`n$related`n").Replace($summaryLine, $summary)
    $baseHead = Get-RemoteBranchSha -BranchName $Base
    $previewItem = [PSCustomObject]@{
        Action = 'PullRequestPreview'; Repository = $Repository; Head = $ExpectedHead
        Branch = $snapshot.Branch; Base = $Base; BaseHead = $baseHead; Draft = $true; Title = $Title; Body = $body
        ApprovalHash = Get-WorkflowApprovalHash -Value @('OpenDraftPR', $Repository, $Base, $baseHead, $snapshot.Branch, $ExpectedHead, $Title, $body)
    }
    if ($Preview) { $previewItem; return }
    Confirm-WorkflowDraft -ActualHash $previewItem.ApprovalHash -ProvidedHash $ApprovalHash
    if ($PSCmdlet.ShouldProcess("$Repository/$($snapshot.Branch)", "Create draft PR into $Base")) {
        if ((Get-RemoteBranchSha -BranchName $snapshot.Branch) -cne $ExpectedHead) { throw 'Remote branch moved before creation.' }
        if ((Get-RemoteBranchSha -BranchName $Base) -cne $baseHead) { throw 'Remote base moved before creation.' }
        try {
            $pr = Invoke-WorkflowApi -Endpoint 'pulls' -Payload @{
                head = $snapshot.Branch; base = $Base; title = $Title; body = $body; draft = $true
            }
        }
        catch {
            $pr = Get-OpenWorkflowPr -BranchName $snapshot.Branch
            if ($null -eq $pr) { throw 'PR creation was not confirmed. Inspect GitHub before retrying.' }
        }
        if ($pr.head.sha -cne $ExpectedHead) { throw 'The PR head moved during creation; review the draft in GitHub.' }
        [PSCustomObject]@{ Action = 'DraftPR'; Number = $pr.number; Url = $pr.html_url }
    }
    return
}

if ($snapshot.Branch -cne 'main' -or (Get-RemoteBranchSha -BranchName 'main') -cne $snapshot.Head) {
    throw 'Use an up-to-date local main branch for release status or rehearsal.'
}
$releaseManifest = (Invoke-WorkflowGit -ArgumentList @('show', 'HEAD:PSAwake.psd1')) -join "`n"
$moduleVersion = [regex]::Match($releaseManifest, "(?m)^\s*ModuleVersion\s*=\s*'([0-9]+\.[0-9]+\.[0-9]+)'\s*$").Groups[1].Value
if (-not $moduleVersion) { throw 'Cannot resolve ModuleVersion from the committed manifest.' }
$changelog = (Invoke-WorkflowGit -ArgumentList @('show', 'HEAD:CHANGELOG.md')) -join "`n"
$releaseEntry = [regex]::Match($changelog, "(?m)^## \[$([regex]::Escape($moduleVersion))\].*$").Value
if ($Action -eq 'ReleaseStatus') {
    $response = Invoke-WorkflowApi -Endpoint "actions/workflows/release.yml/runs?event=workflow_dispatch&branch=main&head_sha=$($snapshot.Head)&per_page=20"
    [PSCustomObject]@{
        Head = $snapshot.Head; Version = $moduleVersion; ChangelogHeading = $releaseEntry
        Rehearsals = @($response.workflow_runs | Select-Object -Property id, status, conclusion, head_sha, html_url)
    }
    return
}
if (-not $Tag -or ($Tag -split '-', 2)[0] -cne "v$moduleVersion" -or -not $releaseEntry) {
    throw 'Supply a rehearsal tag that matches the committed manifest and changelog on main.'
}
$tagParts = $Tag -split '-', 2
if ($tagParts.Count -eq 2) {
    foreach ($part in ($tagParts[1] -split '\.')) {
        if ($part -cmatch '^0[0-9]+$') { throw 'Numeric prerelease identifiers cannot have leading zeros.' }
    }
}
if ($snapshot.Status.Count -ne 0) { throw 'Use a clean main checkout for rehearsal.' }
if ($PSCmdlet.ShouldProcess("$Repository/main", "Dispatch verification-only rehearsal for $Tag at $ExpectedHead")) {
    if ((Get-RemoteBranchSha -BranchName 'main') -cne $ExpectedHead) { throw 'Remote main moved before dispatch.' }
    try {
        $null = Invoke-WorkflowApi -Endpoint 'actions/workflows/release.yml/dispatches' -Payload @{
            ref = 'main'; inputs = @{ release_tag = $Tag }
        }
    }
    catch { throw 'Dispatch was not confirmed. Inspect Actions before retrying; the request may have succeeded.' }
    [PSCustomObject]@{
        Action = 'RehearsalDispatched'; ExpectedHead = $ExpectedHead; Tag = $Tag
        ActionsUrl = "https://github.com/$Repository/actions/workflows/release.yml"
        Note = 'Confirm the run ID, input, tested SHA, and both verification legs in Actions before tagging.'
    }
}
