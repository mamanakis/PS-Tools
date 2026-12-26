#Requires -Version 5.1
<#
.SYNOPSIS
    Interactive contributor guide used by Invoke-PSAwakeWorkflow.ps1 -Action Guide.
.DESCRIPTION
    Collects draft prose or uses safe defaults and asks at each write checkpoint.
    Does not start a model, change GitHub settings, merge, push tags, or publish.
    Invoke through the parent script from the checkout root with Git and gh.
.PARAMETER Repository
    Optional GitHub.com OWNER/REPO; must match the push URL of Remote when supplied.
.PARAMETER Remote
    Named push remote, origin by default.
.PARAMETER Base
    Draft PR base: main (default) or master.
.PARAMETER Phase
    Feature (default), ReleasePrep, or Rehearsal.
.EXAMPLE
    .\tools\Invoke-PSAwakeWorkflow.ps1 -Action Guide -GuidePhase ReleasePrep
.LINK
    docs/governance/contributor-workflow.md
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [AllowEmptyString()]
    [ValidatePattern('^(?:[a-zA-Z0-9-]+/[a-zA-Z0-9_.-]+)?$')]
    [string]$Repository,
    [ValidatePattern('^[a-zA-Z0-9][a-zA-Z0-9_.-]*$')]
    [string]$Remote = 'origin',
    [ValidateSet('main', 'master')]
    [string]$Base = 'main',
    [ValidateSet('Feature', 'ReleasePrep', 'Rehearsal')]
    [string]$Phase = 'Feature'
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
Set-Variable -Name PSNativeCommandUseErrorActionPreference -Value $false -Scope Local -WhatIf:$false
$tool = Join-Path -Path $PSScriptRoot -ChildPath 'Invoke-PSAwakeWorkflow.ps1'

function Show-GuideText {
    [CmdletBinding()]
    [OutputType([void])]
    param([string]$Text)
    # Do not interpret terminal control characters from commits or remote text.
    Write-Information -MessageData ($Text -replace '[\x00-\x08\x0b\x0c\x0e-\x1f\x7f]', '') -InformationAction Continue
}

function Read-GuideText {
    [CmdletBinding()]
    [OutputType([string])]
    param([string]$Prompt, [string]$Default)
    if ($Default) { Show-GuideText -Text "Suggested: $Default" }
    $reply = ([string](Read-Host -Prompt $Prompt)).Trim()
    if ($reply -eq '/stop') { throw 'Guide stopped by the user.' }
    if (-not $reply) { $reply = $Default }
    if ([string]::IsNullOrWhiteSpace($reply)) { throw 'No text entered. Nothing was approved.' }
    $reply
}

function New-GuideDraftFile {
    [CmdletBinding(SupportsShouldProcess)]
    [OutputType([string])]
    param([string]$Text)
    $file = Join-Path -Path ([System.IO.Path]::GetTempPath()) -ChildPath ('psawake-guide-{0}.txt' -f [guid]::NewGuid())
    if ($PSCmdlet.ShouldProcess($file, 'Save private draft text temporarily')) {
        [System.IO.File]::WriteAllText($file, $Text, [System.Text.UTF8Encoding]::new($false))
        $file
    }
}

function Get-GuideGit {
    [CmdletBinding()]
    [OutputType([string])]
    param([string[]]$ArgumentList)
    $lines = & git --no-optional-locks @ArgumentList
    if ($LASTEXITCODE -ne 0) { throw "Git '$($ArgumentList[0])' did not complete. Inspect Git before continuing." }
    $lines
}

if ($WhatIfPreference) { & $tool -Action Plan; return }
$plan = & $tool -Action Plan
if ($Phase -ne 'Rehearsal' -and $plan.Branch -in @('main', 'master', 'HEAD')) {
    throw 'Check out a feature or release-prep branch first. The guide never changes your branch.'
}
if ($Phase -eq 'Rehearsal' -and ($plan.Branch -cne 'main' -or $plan.Status.Count -ne 0)) {
    throw 'Use a clean, up-to-date main checkout for rehearsal.'
}
$urls = @(Get-GuideGit -ArgumentList @('remote', 'get-url', '--push', '--all', $Remote))
$pattern = '^(?:https://github\.com/|git@github\.com:|ssh://git@github\.com/)([a-zA-Z0-9-]+/[a-zA-Z0-9_.-]+?)(?:\.git)?/?$'
if ($urls.Count -ne 1) { throw 'Use a single GitHub.com push remote, or use the manual workflow.' }
$targetMatch = [regex]::Match($urls[0], $pattern, [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
if (-not $targetMatch.Success) { throw 'Use a GitHub.com push remote, or use the manual workflow.' }
$targetRepo = $targetMatch.Groups[1].Value
if ($Repository -and $Repository -ine $targetRepo) { throw 'The named push remote does not match the requested repository.' }
if (-not (Get-Command -Name gh -CommandType Application -ErrorAction SilentlyContinue)) {
    throw 'The interactive GitHub guide needs gh. You can still use Plan/Commit/PushBranch and GitHub in your browser.'
}
Show-GuideText -Text "Phase: $Phase | GitHub: $targetRepo | Push remote: $Remote | Branch: $($plan.Branch) | Base: $Base"
Show-GuideText -Text 'Type /stop at a text prompt to exit. Approved steps are not rolled back.'

if ($Phase -eq 'Rehearsal') {
    $releaseState = & $tool -Action ReleaseStatus -Repository $targetRepo
    Show-GuideText -Text ($releaseState | Select-Object -Property Head, Version, ChangelogHeading | Format-List | Out-String)
    Show-GuideText -Text ($releaseState.Rehearsals | Format-Table -Property id, status, conclusion, html_url | Out-String)
    $candidate = Read-GuideText -Prompt 'Rehearsal tag (Enter uses suggestion)' -Default "v$($releaseState.Version)-rc.1"
    if ((Read-Host -Prompt "Dispatch verification only for $candidate at $($plan.Head)? Type yes to dispatch") -ne 'yes') { return }
    if ($PSCmdlet.ShouldProcess("$targetRepo/main", "Dispatch rehearsal for $candidate")) {
        & $tool -Action RehearseRelease -Repository $targetRepo -ExpectedHead $plan.Head -Tag $candidate -Confirm:$false
    }
    Show-GuideText -Text 'Check the exact input, tested SHA, and both Windows legs in Actions. The maintainer tags and publishes separately.'
    return
}

$issueNumber = 0
$issueRelation = 'Refs'
$overview = ''
if ($Phase -eq 'Feature') {
    Show-GuideText -Text ("Staged paths:`n" + ($plan.Staged -join "`n"))
    Show-GuideText -Text 'Use the private security process for vulnerabilities. Nothing will be posted without approval.'
    $issueStep = Read-GuideText -Prompt 'Issue: search, existing, skip, or /stop (Enter searches)' -Default 'search'
    if ($issueStep -notin @('search', 'existing', 'skip')) { throw 'Choose search, existing, or skip.' }
    if ($issueStep -eq 'search') {
        $searchWords = Read-GuideText -Prompt 'Search words for the feature'
        $results = @(& $tool -Action FindIssues -Repository $targetRepo -Query $searchWords)
        if ($results.Count) { Show-GuideText -Text ($results | Format-Table -Property number, state, title, html_url -Wrap | Out-String) }
        else { Show-GuideText -Text 'No matching issues returned. Check GitHub if you are unsure.' }
        $issueStep = Read-GuideText -Prompt 'Choose: new, existing, skip, or /stop'
    }
    switch ($issueStep) {
        'existing' {
            $numberText = Read-GuideText -Prompt 'Existing issue number'
            if (-not [int]::TryParse($numberText, [ref]$issueNumber) -or $issueNumber -lt 1) { throw 'Use a positive issue number.' }
        }
        'new' {
            $featureTitle = Read-GuideText -Prompt 'Feature title (prefix is added automatically)'
            $problem = Read-GuideText -Prompt 'What problem does this solve?'
            $overview = Read-GuideText -Prompt 'What should change?'
            $alternatives = Read-GuideText -Prompt 'Alternatives (Enter uses suggestion)' -Default 'None recorded.'
            $bodyText = "## Problem / Use Case`n`n$problem`n`n## Proposed Solution`n`n$overview`n`n## Alternatives Considered`n`n$alternatives"
            $issueFile = New-GuideDraftFile -Text $bodyText -Confirm:$false
            try {
                $issueArgs = @{ Action = 'OpenIssue'; Repository = $targetRepo; Title = $featureTitle; IssueBodyFile = $issueFile }
                $draft = & $tool @issueArgs -Preview
                Show-GuideText -Text "$($draft.Repository) [$($draft.Label)]`n$($draft.Title)`n`n$($draft.Body)"
                if ((Read-Host -Prompt 'Type yes to post this exact issue, or press Enter to stop') -ne 'yes') { return }
                if (-not $PSCmdlet.ShouldProcess($targetRepo, 'Post approved feature issue')) { return }
                $posted = & $tool @issueArgs -ApprovalHash $draft.ApprovalHash -Confirm:$false
                $posted
                $issueNumber = $posted.Number
            }
            finally { Remove-Item -LiteralPath $issueFile -Force -ErrorAction SilentlyContinue }
        }
        'skip' { Show-GuideText -Text 'Continue without an issue only if your contribution does not require one.' }
        default { throw 'Choose search first to create a new issue, or choose existing or skip.' }
    }
    if ($issueNumber) {
        $relationReply = ([string](Read-Host -Prompt "Does this PR fully resolve #${issueNumber}? Type closes or resolves to auto-close on merge; Enter merely references it")).Trim().ToLowerInvariant()
        if ($relationReply -eq 'closes') { $issueRelation = 'Closes' }
        elseif ($relationReply -eq 'resolves') { $issueRelation = 'Resolves' }
    }
}
else {
    $releaseStep = Read-GuideText -Prompt 'Release prep: prepare metadata or continue with existing work (Enter continues)' -Default 'continue'
    if ($releaseStep -eq 'prepare') {
        $version = Read-GuideText -Prompt 'Approved new version (X.Y.Z)'
        $date = Read-GuideText -Prompt 'Release date, YYYY-MM-DD (Enter uses today)' -Default ((Get-Date).ToString('yyyy-MM-dd', [System.Globalization.CultureInfo]::InvariantCulture))
        $notes = Read-GuideText -Prompt 'Concise manifest release notes (no version prefix)'
        $metadataArgs = @{ Action = 'PrepareRelease'; Version = $version; ReleaseDate = $date; ReleaseNotes = $notes }
        $metadataDraft = & $tool @metadataArgs -Preview
        Show-GuideText -Text ($metadataDraft | Format-List | Out-String)
        if ((Read-Host -Prompt 'Type yes to edit PSAwake.psd1 and CHANGELOG.md exactly as shown') -ne 'yes') { return }
        if (-not $PSCmdlet.ShouldProcess($plan.Branch, 'Apply reviewed release metadata')) { return }
        & $tool @metadataArgs -ApprovalHash $metadataDraft.ApprovalHash -Confirm:$false | Out-Null
        $metadataDiffArgs = @('diff', '--no-ext-diff', '--no-color', '--', 'PSAwake.psd1', 'CHANGELOG.md')
        $metadataDiff = (Get-GuideGit -ArgumentList $metadataDiffArgs) -join "`n"
        Show-GuideText -Text $metadataDiff
        if ((Read-Host -Prompt 'Type yes to stage only these two metadata files') -ne 'yes') { return }
        if (-not $PSCmdlet.ShouldProcess($plan.Branch, 'Stage the two release metadata files')) { return }
        $stagePlan = & $tool -Action Plan
        if ($stagePlan.Head -cne $metadataDraft.Head -or $stagePlan.Branch -cne $metadataDraft.Branch -or $stagePlan.Staged.Count -ne 0 -or
            ((Get-GuideGit -ArgumentList $metadataDiffArgs) -join "`n") -cne $metadataDiff) {
            throw 'Release metadata or Git state changed before staging. Review the diff again.'
        }
        Get-GuideGit -ArgumentList @('add', '--', 'PSAwake.psd1', 'CHANGELOG.md')
        $overview = "Prepare the v$version manifest metadata and dated changelog."
    }
    elseif ($releaseStep -ne 'continue') { throw 'Choose prepare or continue.' }
}

$plan = & $tool -Action Plan
if ($plan.Staged.Count -eq 0 -and $plan.Status.Count -gt 0) {
    throw 'There are unstaged changes but no staged changes. Stage only the intended paths, then rerun the guide and select the existing issue if one was posted.'
}
if ($plan.Staged.Count -gt 0) {
    Show-GuideText -Text ((Get-GuideGit -ArgumentList @('diff', '--cached', '--no-ext-diff', '--no-color')) -join "`n")
    $commitSubject = Read-GuideText -Prompt 'Commit subject (imperative, at most 72 characters)'
    if ($commitSubject.Length -gt 72) { throw 'Commit subject exceeds 72 characters.' }
    $commitDefault = if ($overview) { $overview } else { 'See the staged changes for details.' }
    $commitBody = Read-GuideText -Prompt 'Commit explanation (Enter uses suggestion)' -Default $commitDefault
    $messageFile = New-GuideDraftFile -Text "$commitSubject`n`n$commitBody" -Confirm:$false
    try {
        Show-GuideText -Text "$($plan.Branch) at $($plan.Head)`n`n$commitSubject`n`n$commitBody"
        if ((Read-Host -Prompt 'Type yes to commit this message and the displayed staged diff') -ne 'yes') { return }
        if (-not $PSCmdlet.ShouldProcess($plan.Branch, 'Commit reviewed staged changes')) { return }
        & $tool -Action Commit -PlanId $plan.PlanId -MessageFile $messageFile -Confirm:$false
    }
    finally { Remove-Item -LiteralPath $messageFile -Force -ErrorAction SilentlyContinue }
}
$plan = & $tool -Action Plan
if ($plan.Status.Count -gt 0) { throw 'The checkout is not clean. Review remaining changes before the push and PR.' }
$reviewedStatus = & $tool -Action Status -Repository $targetRepo -Base $Base
if ($reviewedStatus.PSObject.Properties['PullRequest']) {
    $reviewedStatus.PullRequest
    if (-not $reviewedStatus.CurrentHeadMatches) { throw 'An open PR points to a different commit. Review it in GitHub before updating its branch.' }
    Show-GuideText -Text 'An open PR already points to this commit. It was not edited.'
    return
}
# Compare against the live base, not a potentially stale local tracking branch.
$baseRef = 'refs/heads/' + $Base
$baseLine = Get-GuideGit -ArgumentList @('ls-remote', '--exit-code', $urls[0], $baseRef)
$baseSha = ($baseLine -split '\s+')[0]
if ($baseSha -cnotmatch '^[a-f0-9]{40}$') { throw 'Could not resolve the remote base.' }
$null = Get-GuideGit -ArgumentList @('cat-file', '-e', "${baseSha}^{commit}")
$range = "${baseSha}...$($plan.Head)"
if ($plan.Head -ceq $baseSha) { throw 'The branch has no changes against the remote base.' }
Show-GuideText -Text ((Get-GuideGit -ArgumentList @('diff', '--stat', '--no-ext-diff', $range)) -join "`n")
Show-GuideText -Text ((Get-GuideGit -ArgumentList @('log', '--format=%h %s', "${baseSha}..$($plan.Head)")) -join "`n")
$lastSubject = Get-GuideGit -ArgumentList @('log', '-1', '--format=%s', $plan.Head)
$prTitle = Read-GuideText -Prompt 'Draft PR title (Enter uses latest commit subject)' -Default $lastSubject
$prSummary = Read-GuideText -Prompt 'Draft PR summary (plain prose for the full branch diff)' -Default $overview
$validation = Read-GuideText -Prompt 'Local gates: run or validated (Enter runs; validated means you already ran the required gates on this revision)' -Default 'run'
if ($validation -eq 'run') {
    if (-not $PSCmdlet.ShouldProcess($plan.Head, 'Run the non-formatting local build gates')) { return }
    $build = Join-Path -Path $PSScriptRoot -ChildPath '../Invoke-Build.ps1'
    $gate = & $build -CheckFormat -Coverage -PassThru
    if (-not $gate.Succeeded) { throw 'Local gates did not report success.' }
    & python -B tools/psawake_check_docs_links.py
    if ($LASTEXITCODE -ne 0) { throw 'The tracked Markdown link check did not pass.' }
}
elseif ($validation -ne 'validated') { throw 'Local gates not confirmed. No push or PR was attempted.' }
$freshPlan = & $tool -Action Plan
if ($freshPlan.PlanId -cne $plan.PlanId -or $freshPlan.Status.Count -gt 0) { throw 'The checkout changed during review or validation. Restart the guide.' }
if ((Read-Host -Prompt "Type yes to push $($plan.Head) to $targetRepo/$($plan.Branch)") -ne 'yes') { return }
if (-not $PSCmdlet.ShouldProcess("$targetRepo/$($plan.Branch)", 'Push the reviewed branch')) { return }
& $tool -Action PushBranch -Repository $targetRepo -Remote $Remote -ExpectedHead $plan.Head -ExpectedBranch $plan.Branch -Confirm:$false

$summaryFile = New-GuideDraftFile -Text $prSummary -Confirm:$false
try {
    $prArgs = @{
        Action = 'OpenDraftPR'; Repository = $targetRepo; Base = $Base; ExpectedHead = $plan.Head; ExpectedBranch = $plan.Branch
        Title = $prTitle; SummaryFile = $summaryFile; IssueRelation = $issueRelation
    }
    if ($issueNumber) { $prArgs['IssueNumber'] = $issueNumber }
    $prDraft = & $tool @prArgs -Preview
    if ($prDraft.Action -eq 'ExistingPR') { $prDraft; return }
    if ($prDraft.BaseHead -cne $baseSha) { throw 'The remote base moved. Review the new branch diff before opening a PR.' }
    Show-GuideText -Text "$($prDraft.Repository): $($prDraft.Branch) into $($prDraft.Base) at $($prDraft.Head)`n$($prDraft.Title)`n`n$($prDraft.Body)"
    if ((Read-Host -Prompt 'Type yes to open this exact draft PR, or Enter to stop') -ne 'yes') { return }
    if (-not $PSCmdlet.ShouldProcess($targetRepo, 'Open approved draft PR')) { return }
    & $tool @prArgs -ApprovalHash $prDraft.ApprovalHash -Confirm:$false
    Show-GuideText -Text 'The PR is a draft. Review the evidence and complete normal GitHub review and merge manually.'
}
finally { Remove-Item -LiteralPath $summaryFile -Force -ErrorAction SilentlyContinue }
