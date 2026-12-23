#Requires -Version 5.1
<#
.SYNOPSIS
    Optionally assist with the PSAwake commit, draft PR, and release rehearsal workflow.
.DESCRIPTION
    Plan is local and read-only. Remote inspection and draft PR/rehearsal operations
    use an authenticated gh CLI. No action replaces a governance or release gate.
#>
[CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'Medium')]
param(
    [ValidateSet('Plan', 'Status', 'Commit', 'PushBranch', 'OpenDraftPR', 'ReleaseStatus', 'RehearseRelease')]
    [string]$Action = 'Plan',

    [ValidatePattern('^[a-zA-Z0-9-]+/[a-zA-Z0-9_.-]+$')]
    [string]$Repository,

    [ValidateSet('main', 'master')]
    [string]$Base = 'main',

    [ValidatePattern('^[a-zA-Z0-9][a-zA-Z0-9_.-]*$')]
    [string]$Remote = 'origin',

    [ValidatePattern('^[a-f0-9]{40}$')]
    [string]$ExpectedHead,

    [ValidatePattern('^[a-fA-F0-9]{64}$')]
    [string]$PlanId,

    [string]$MessageFile,
    [string]$Title,
    [string]$SummaryFile,

    [ValidateRange(1, 2147483647)]
    [int]$IssueNumber,

    [ValidateSet('Refs', 'Closes')]
    [string]$IssueRelation = 'Refs',

    [ValidatePattern('^v(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)(?:-[0-9A-Za-z-]+(?:\.[0-9A-Za-z-]+)*)?$')]
    [string]$Tag
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
Set-Variable -Name PSNativeCommandUseErrorActionPreference -Value $false -Scope Local

function Invoke-WorkflowGit {
    param([string[]]$ArgumentList)
    $resultLines = & git --no-optional-locks @ArgumentList
    if ($LASTEXITCODE -ne 0) { throw "Git operation '$($ArgumentList[0])' failed (exit $LASTEXITCODE)." }
    $resultLines
}

function Invoke-WorkflowApi {
    param([string]$Endpoint, [hashtable]$Payload)
    $nativeArgs = @('api', '--hostname', 'github.com', '-H', 'X-GitHub-Api-Version: 2022-11-28')
    $path = $null
    try {
        if ($null -ne $Payload) {
            $path = Join-Path -Path ([System.IO.Path]::GetTempPath()) -ChildPath ('psawake-gh-{0}.json' -f [guid]::NewGuid())
            $json = $Payload | ConvertTo-Json -Depth 8 -Compress
            [System.IO.File]::WriteAllText($path, $json, [System.Text.UTF8Encoding]::new($false))
            $nativeArgs += @('--method', 'POST', '--input', $path)
        }
        $nativeArgs += "repos/$Repository/$Endpoint"
        $lines = & gh @nativeArgs
        if ($LASTEXITCODE -ne 0) { throw "GitHub API request failed (exit $LASTEXITCODE)." }
        if ($null -ne $lines) { ($lines -join "`n") | ConvertFrom-Json }
    }
    finally {
        if ($null -ne $path) { Remove-Item -LiteralPath $path -Force -ErrorAction SilentlyContinue }
    }
}

function Get-WorkflowSnapshot {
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
    param([string]$Path)
    if ([string]::IsNullOrWhiteSpace($Path)) { throw 'Supply a reviewed text file.' }
    $item = Get-Item -LiteralPath $Path
    if ($item -isnot [System.IO.FileInfo] -or $item.Length -gt 60000) { throw 'Expected a text file no larger than 60 KB.' }
    $text = [System.IO.File]::ReadAllText($item.FullName, [System.Text.UTF8Encoding]::new($false, $true))
    if ([string]::IsNullOrWhiteSpace($text) -or $text.Contains([string][char]0)) { throw 'Expected nonempty text without NUL.' }
    $text.Trim()
}

function Get-RemoteBranchSha {
    param([string]$BranchName)
    $encoded = [uri]::EscapeDataString($BranchName)
    (Invoke-WorkflowApi -Endpoint "git/ref/heads/$encoded").object.sha
}

function Get-OpenWorkflowPr {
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

$workRoot = [System.IO.Path]::GetFullPath((Join-Path -Path $PSScriptRoot -ChildPath '..'))
if ((Get-Location).Path -ne $workRoot) { throw 'Run this helper from the root of its checkout.' }
$snapshot = Get-WorkflowSnapshot
if ($Action -eq 'Plan') { $snapshot; return }

if ($snapshot.Branch -eq 'HEAD') { throw 'Check out a named branch before using this action.' }
if ($Action -notin @('Status', 'ReleaseStatus', 'RehearseRelease') -and $snapshot.Branch -in @('main', 'master')) {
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

if (-not $Repository) { throw 'Supply -Repository OWNER/REPO explicitly.' }
if ($Action -notin @('Status', 'ReleaseStatus') -and (-not $ExpectedHead -or $snapshot.Head -cne $ExpectedHead)) {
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
        $issue = Invoke-WorkflowApi -Endpoint "issues/$IssueNumber"
        if ($issue.PSObject.Properties['pull_request']) { throw 'The related number is a PR, not an issue.' }
        $related = "$IssueRelation #$IssueNumber"
    }
    $body = $template.Replace("`nCloses #`n", "`n$related`n").Replace($summaryLine, $summary)
    if ($PSCmdlet.ShouldProcess("$Repository/$($snapshot.Branch)", "Create draft PR into $Base")) {
        if ((Get-RemoteBranchSha -BranchName $snapshot.Branch) -cne $ExpectedHead) { throw 'Remote branch moved before creation.' }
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
