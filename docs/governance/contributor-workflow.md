# Contributor Workflow and CI Evidence

[CONTRIBUTING.md](../../CONTRIBUTING.md), [Coding Standards](coding-standards.md), and the [Release Process](release-process.md) apply whether you use the helper or not. GitHub CLI (`gh`) is optional on contributor machines. Neither AI nor the helper is required to contribute or release.

## Start the interactive guide

On your feature branch, stage only your intended changes (or use a branch you already committed). Run one command from the root:

```powershell
.\tools\Invoke-PSAwakeWorkflow.ps1 -Action Guide
```

The guide shows the named push remote and its GitHub.com repository. It checks for related feature issues, fills the issue and PR templates with your reviewed prose, and stops separately before posting the issue, committing, pushing, and opening a draft PR. Enter `yes` at the relevant checkpoint; Enter without `yes` stops. Type `/stop` at a text prompt to exit. It uses no model. The optional local build runs read-only formatting/lint and the regular test/build gates without autoformatting; confirm prior validation only if it applies to the exact revision. Do not use the guide for public vulnerability reporting. Rerun on the same branch and choose the existing issue number if you resume after posting; the guide returns an existing matching PR without editing it.

Use the same entry point for the next release phases:

```powershell
# On a dedicated release-prep branch:
.\tools\Invoke-PSAwakeWorkflow.ps1 -Action Guide -GuidePhase ReleasePrep
# If rehearsal is required or chosen, on clean, up-to-date main after release prep:
.\tools\Invoke-PSAwakeWorkflow.ps1 -Action Guide -GuidePhase Rehearsal
```

`ReleasePrep` can propose and apply the standard manifest version/notes and dated changelog changes after review. It refuses an unexpected layout and does not choose SemVer. Review the final diff and any other governance-required files. `Rehearsal` shows the committed version and recent runs and asks before dispatching verification only. The guide does not merge, tag, or publish. `Guide -WhatIf` shows a local plan without prompts or writes.

### Use a repo-aware agent instead

Ask: **“Use the contributor-workflow skill to take this branch from feature issue to draft PR. Show me each draft and wait for approval before posting.”** The [repo-local skill](../../.agents/skills/contributor-workflow/SKILL.md) sequences the existing drafting and governance skills, then uses the same helper actions with exact-preview approval. Provide your own approved prose instead if you do not want AI assistance. GitHub writes require a repo-enabled terminal with `gh`; GitHub in the browser remains the manual alternative.

#### Opt in to merge, rehearse, and push one release tag

In a repo-enabled agent session, ask: **“Use `contributor-workflow --through-tag` for `OWNER/PS-Tools`, remote `origin`, from `<branch>` into `main`, releasing `vX.Y.Z`. Leave the `release` environment approval to me.”** Approve the resulting single plan after reviewing the refs, PR content, verification gates, and exact tag. The [through-tag skill mode](../../.agents/skills/contributor-workflow/SKILL.md#through-tag-opt-in) can write the approved PR, merge after required reviews and checks, run and verify a rehearsal when required or chosen, and push the one annotated tag at the verified SHA. It stops at the separate tag run's `release` environment approval. Use it only when GitHub's required reviewers and tag rules have been verified and the intended human reviewer is eligible. Human-only PR reviews or interactive tests remain mandatory where applicable. This is a skill option, not a switch on the PowerShell helper; the helper's capabilities and default checkpoints are unchanged.

## Manual or assisted workflow

| Step | Manual | Optional helper |
| --- | --- | --- |
| Feature issue | Use the GitHub feature-request form. | `FindIssues` searches related issues; `OpenIssue -Preview` returns the exact title, body, label, and approval hash required to post. |
| Prepare | Review the staged index with `git diff --cached`; run the applicable local gates from the contributing guide before opening a PR. The optional hook checks staged PowerShell formatting and workflow expressions, not Pester. | `Plan` reports `Head`, `Tree`, `PlanId`, staged paths, and working-tree status. It does not modify the index. |
| Commit | `git commit` using the reviewed staged files and message. | `Commit` checks a reviewed `PlanId` and uses a UTF-8 message file. It never stages files or bypasses Git hooks. |
| Push | Push your feature branch to your intended GitHub remote. | `PushBranch` checks the explicit GitHub.com repository against the remote push URL and pushes only the selected feature ref, not tags. |
| Draft PR | Open a draft in the GitHub web UI with the PR template. Open a feature issue first for larger changes; report vulnerabilities privately as specified in [SECURITY.md](../../SECURITY.md). | `OpenDraftPR` verifies the remote head, accepts reviewed title/summary and optional existing issue, and reuses a matching open PR without editing it. `Status` reports GitHub's current PR checks and review decision; confirm that the returned SHA is the revision you reviewed. |
| Rehearse and release | Merge in GitHub. On updated `main`, follow the [Release Process](release-process.md), including manifest/changelog updates and human checks. Run a rehearsal in Actions when required or chosen, then tag and publish through the documented gates. | `ReleaseStatus` reports committed version, changelog heading, and recent rehearsal runs for the local/remote `main` SHA. `RehearseRelease` dispatches verification only; check the run input, checkout SHA, and both verification legs yourself. The helper never merges, changes settings, pushes a tag, or publishes. |

Run the optional helper from the repository root. `Plan`, `Commit`, `PushBranch`, and `PrepareRelease` use Git without `gh`. Remote GitHub actions use `gh` authenticated to GitHub.com with permission for the requested operation; the web UI is an equivalent alternative. The helper does not install tools or decide SemVer. The interactive guide can run local validation and review a standard metadata update; the underlying atomic actions remain available. All write actions support `-WhatIf` (preflight reads can still occur). Avoid changing the repository from another shell during apply.

```powershell
$tool = '.\tools\Invoke-PSAwakeWorkflow.ps1'
$repo = 'OWNER/PS-Tools' # Set your GitHub.com target explicitly.
$plan = & $tool
& $tool -Action Commit -PlanId $plan.PlanId -MessageFile 'C:\temp\commit.txt' -WhatIf
# After reviewing the staged diff and message, repeat without -WhatIf.
$plan = & $tool # Refresh after committing.
& $tool -Action PushBranch -Repository $repo -ExpectedHead $plan.Head -ExpectedBranch $plan.Branch
$prArgs = @{
    Action = 'OpenDraftPR'; Repository = $repo; ExpectedHead = $plan.Head
    ExpectedBranch = $plan.Branch; Title = 'Describe the change'; SummaryFile = 'C:\temp\pr-summary.md'
}
$draft = & $tool @prArgs -Preview
$draft | Format-List
# In a separate step, after reviewing the preview (if not an ExistingPR):
& $tool @prArgs -ApprovalHash $draft.ApprovalHash
& $tool -Action Status -Repository $repo
```

`OpenIssue`, `PrepareRelease`, and `OpenDraftPR` require an `ApprovalHash` from an unchanged preview before writing. A matching existing PR is returned without editing it. For available tools and validation commands, see [Repository Tools](repository-tools.md).

Store drafts outside the checkout or deliberately exclude them from staging. `OpenDraftPR` is for same-repository branches; use GitHub's web form for a PR across a fork boundary. Pass `-IssueNumber` (one or more existing issue numbers) and explicitly select `-IssueRelation Closes` or `-IssueRelation Resolves` when the change fully resolves the issue(s) (multiple issues emit one keyword per issue, e.g., `Closes #13, Closes #14`). Keep the default `Refs` for partial work, and omit `-IssueNumber` when no issue applies (such as release-prep PRs). The helper does not automatically check template boxes. If a request fails or the ref moves, inspect GitHub before retrying. AI can draft a commit message, issue, PR, or comment for review. The contributor workflow hands approved actions to the helper, and never attests to unobserved checks. Handwritten text works the same way.

After merging release preparation, on clean, current `main`:

```powershell
$plan = & $tool
& $tool -Action ReleaseStatus -Repository $repo
& $tool -Action RehearseRelease -Repository $repo -ExpectedHead $plan.Head -Tag 'vX.Y.Z-rc.1'
```

Substitute a real candidate version matching the committed manifest and changelog. GitHub dispatch resolves a named branch; a race is possible, so a run for a different SHA does not count. A reported successful run is not itself permission to tag. The release workflow still builds and verifies its own exact artifacts.

## Pester evidence reuse on pushes to main

PSAwake CI runs on PRs, pushes to `main`/`master`, merge queue check requests, and manual dispatch. The GitHub Actions workflow uses Python's standard library and GitHub's API for evidence and does not depend on the contributor helper or `gh`. The Pester matrix still reports both existing check names. Lint, Markdown links, installer build/smoke, and release verification always execute as before. PR, merge queue, and manually dispatched CI runs always run Pester fresh, as do pushes to `master`.

A fresh test run uploads its normal NUnit and JaCoCo reports and a separate small JSON receipt (14-day retention). `git rev-parse 'HEAD^{tree}'` after checkout identifies the tracked snapshot. An exact evidence key also includes each leg's Windows image/build/architecture, PowerShell and pinned Pester versions, and coverage floor. The tree covers committed test scripts, tooling, settings, and the workflow. Changes to these inputs, a missing receipt, bad digest, ambiguous provenance, a skipped/failed test, or an API error cause a retest. Reuse does not create a new fresh receipt. An accepted receipt gets a link to the original Pester job and coverage in the `main` run summary.

### Per-edition decision flow

PSAwake CI makes this decision separately for `pwsh7` and `winps51`.

```mermaid
flowchart TD
    Trigger{"Push to main?"}
    Lookup["Look up the exact tree and toolchain key"]
    Verified{"Trusted PR receipt verified?"}
    OptIn{"PSAWAKE_CI_REUSE is true?"}
    Report["Would reuse<br/>Link the original fresh job"]
    Reuse["Link the original job<br/>Skip Pester for this edition only"]
    Fresh["Run Pester and enforce coverage"]

    Trigger -->|No| Fresh
    Trigger -->|Yes| Lookup
    Lookup --> Verified
    Verified -->|No or unavailable| Fresh
    Verified -->|Yes| OptIn
    OptIn -->|No| Report
    Report --> Fresh
    OptIn -->|Yes| Reuse
```

A matching key locates candidates; it does not establish PR provenance. A source
run with an empty `pull_requests` list cannot supply a reusable receipt. During
report-only validation, record the source run ID, attempt, and `pull_requests`
field while the PR is open. Check the same run again when the merge push starts.

### Maintainer rollout

1. In GitHub **Settings → Secrets and variables → Actions → Variables**, set `PSAWAKE_CI_TRUSTED_ACTORS` to the GitHub login(s) of maintainers who control the source branches (comma or space separated). Do not add bots or general contributors. Without this variable, all Pester jobs run fresh. Receipts are accepted only from same-repository, successful `pull_request` runs to `main` by allowlisted original and triggering actors; only grant access to branches trusted maintainers control. Do not enable reuse if those branches or accounts are not a suitable trust boundary.
2. Leave `PSAWAKE_CI_REUSE` unset or `false`. After this workflow is on `main`, merge a test PR and inspect both Windows summaries for `Would reuse` and their original job links. Try an exact-tree merge and an intentionally changed tree or expired/missing receipt. Both should still execute Pester in report-only mode.
3. Set `PSAWAKE_CI_REUSE` to `true` only after confirming the evidence and checking live branch protection names. An exact match reuses only the corresponding Pester leg on the post-merge run. Unset the variable to disable reuse immediately for subsequent runs. Use manual dispatch for a fresh comparison.

A source run's synthetic merge commit can become unavailable after the PR closes; that is a cache miss, not a failure. Evidence reuse is not a release control and is not a claim that a Windows configuration outside the recorded runner image was tested.
