# PSAwake — Versioning & Release Process

This document describes how versions, changelogs, local verification gates, and automated GitHub Releases are managed in **PSAwake**.

---

## 1. Semantic Versioning & Tagging Policy

`PSAwake` adheres strictly to [Semantic Versioning 2.0.0](https://semver.org/spec/v2.0.0.html) (`MAJOR.MINOR.PATCH`):

- **MAJOR (`X.0.0`):** Breaking changes to exported cmdlet parameters, error IDs, output types, or minimum PowerShell version.
- **MINOR (`X.Y.0`):** Backwards-compatible new features, switches, ETS properties, or packaging capabilities.
- **PATCH (increment `Z` in `X.Y.Z`):** Backwards-compatible bug fixes, security hardening, and documentation/help improvements.
- **Pre-Releases (`vX.Y.Z-rc.1`):** Supported by `.github/workflows/release.yml`; automatically marked `--prerelease` on GitHub Releases while verifying `ModuleVersion == X.Y.Z` in `PSAwake.psd1`.

---

## 2. Pre-Release Checklist (Maintainer)

Before creating a release tag, complete and commit the following updates on `main`:

1. **Bump Manifest Metadata (`PSAwake.psd1`):**
   - Update `ModuleVersion = 'X.Y.Z'`.
   - Update `PrivateData.PSData.ReleaseNotes` with a concise summary for `vX.Y.Z`.
2. **Update Documentation & `CHANGELOG.md`:**
   - Move items under `## [Unreleased]` in [CHANGELOG.md](../../CHANGELOG.md) into the section for `X.Y.Z` (following [Keep a Changelog](https://keepachangelog.com/en/1.1.0/)). A rehearsal or prerelease may use `TBD`; before pushing a stable tag replace it with the actual release date (`## [X.Y.Z] - YYYY-MM-DD`). The stable tag build rejects missing, empty, or undated release entries.
   - Update the `[Unreleased]` and `[X.Y.Z]` comparison links at the bottom of `CHANGELOG.md`.
   - Update affected contracts, help, and feature-introduction notes. The [module manifest](../../PSAwake.psd1) is authoritative for the current module version; use the release tag to identify the matching documentation revision.
3. **Run Full Local Quality Gates (`Invoke-Build.ps1`):**
   ```powershell
   .\Invoke-Build.ps1 -FixEncoding -Format -Coverage -Verbosity Normal
   ```
   Confirm all four gates pass with zero `PSScriptAnalyzer` warnings and `>= 85%` code coverage.
4. **Review Advisory Results:** Check the latest relevant Actions runs and handle findings as described below. This review does not replace the CI or release verification jobs.
5. **Verify Built-In Help Rendering:**
   ```powershell
   Import-Module .\PSAwake.psd1 -Force
   Get-Help about_PSAwake
   Get-Help Start-Awake -Full
   Get-Help Invoke-WithAwake -Full
   Get-Help Get-AwakeStatus -Full
   Get-Help Export-AwakeAgentSkills -Full
   ```

---

## 3. Tagging & Automated Publishing (`release.yml`)

Push an annotated SemVer tag matching `PSAwake.psd1`:

```powershell
git tag -a vX.Y.Z -m "Release vX.Y.Z"
git push origin vX.Y.Z
```

Pushing a `v*` tag triggers `.github/workflows/release.yml`. The workflow builds once, tests the exact package files on GitHub-hosted Windows runners, signs their checksum manifest, and publishes without rebuilding. The Git tag and package files are not themselves signed by this workflow.

### Stage 1: `build` (`contents: read`)
- Checks out the event commit and validates that the `vX.Y.Z` portion of the tag matches `PSAwake.psd1`.
- Compiles `Install-PSAwake.ps1` and packs `PSAwake-<tag>.zip` from the installer-staged runtime files (UTF-8 with BOM and CRLF) plus the package-specific README, license, and changelog. The package README links to the source commit. The link checker runs on both the staged package and the extracted ZIP.
- Creates `SHA256SUMS.txt` and release notes from the matching changelog section, source commit, workflow run link, and package hashes. Uploads them with the two packages as one artifact retained for 30 days and exposes the artifact ID and checksum-manifest hash as build outputs.

### Stage 2: `verify` (`contents: read`)
- Runs shared format, manifest and analyzer gates on Core, and the shared pinned Pester and coverage gate on **PowerShell 7** and **Windows PowerShell 5.1**. `PSAwake.BuildSettings.psd1` defines the versions and threshold. Each leg retains its fresh NUnit and JaCoCo reports for 30 days in `release-pester-<edition>-attempt-<n>`; a passing verification leg requires both reports.
- Both legs download by the same build artifact ID and fail if the manifest hash or either package hash differs. They preview and stage the installer in a temporary Documents folder, compare SHA-256 for each manifest-listed file with the extracted ZIP, then import both copies. They verify version, help-file presence, and both the full `Get-AwakeStatus` object and the `-Quiet` Boolean. The job summary reports the engine and the tested hashes. A separate runner process checks same-version replacement, side-by-side version preservation, relative Documents paths, successful rollback after an injected activation failure, retained backup files and diagnostics after an injected rollback failure, and profile preservation through uninstall. A native test verifies real Win32 acquisition and prior-state restoration. The acceptance summary records the Windows build and PowerShell version and labels injected decisions versus native checks. Each edition retains a separate NUnit acceptance report. Test `-Confirm` interactively on each engine in a disposable Documents root before release; the approval fixtures do not exercise the console prompt UI.

To run the [shared acceptance runner](../../tools/Test-PSAwakeInstallerAcceptance.ps1) locally in either Windows edition, see [Repository Tools](repository-tools.md#run-installer-acceptance-locally).

### Stage 3: `publish` (`environment: release`, `contents: write`, `id-token: write`)
- Runs only on a tag push after both matrix legs pass. Configure the `release` environment's required reviewers and deployment rules in GitHub; naming the environment in YAML does not configure reviewer approval.
- Downloads the same artifact by ID and rechecks the checksum manifest, package hashes, and release notes. It does not check out source or rebuild the installer or ZIP.
- Uses the pinned Cosign installer action. Signs the unchanged `SHA256SUMS.txt` with GitHub Actions OpenID Connect and verifies the resulting `SHA256SUMS.txt.sigstore.json` against the exact `.github/workflows/release.yml` tag identity before publishing.
- Checks that the remote tag still resolves to the tested commit and creates the GitHub Release with `--verify-tag` to require an existing remote tag, not a tag signature. Existing releases and drafts are not edited or overwritten. If a previous run left a draft, inspect it before retrying; for a correction to a published release, use a new version tag. Protect release tags in GitHub to prevent retagging outside this workflow.

### Rehearse without publishing

The [optional contributor helper](contributor-workflow.md) can dispatch and inspect a rehearsal. The GitHub web workflow below and all maintainer verification steps remain available without it.

Once the workflow is on the default branch, use **Actions → PSAwake Release → Run workflow** and select the source ref and a release tag matching that ref's module version (for example, `v2.5.0-rc.1` for `2.5.0`). The input tag need not exist for a rehearsal. This runs `build` and both `verify` legs without invoking the signer or publishing. To exercise signing and publishing as well, push an unused prerelease tag after the rehearsal passes. Use the manual Sigstore check below for prereleases; the verified-install bootstrap accepts stable tags only. Use an isolated `-DocumentsRoot` to test a prerelease without replacing a stable module with the same numeric version. If build artifacts have expired, a new workflow run must build and retest them.

### Record release evidence

Use the release run's existing **Summary**, job results, and build artifact.
For the rehearsal and again for the tag-triggered release, review and record:

- **Tested commit and assets:** Record the run link, full checkout SHA, and
  SHA-256 for `Install-PSAwake.ps1` and `PSAwake-<tag>.zip`. Both verification
  summaries must match the build's commit and artifact hashes. For publication,
  confirm the released assets match the signed `SHA256SUMS.txt`. A rehearsal's
  hashes do not stand in for the tag run's hashes.
- **Fresh automated results by edition:** In the same run record the Core
  and Desktop version and job result, plus the outcome of the Pester/coverage,
  exact-asset smoke, and installer acceptance steps. Use job conclusions/logs
  for failed or skipped steps; a missing success summary is not a pass.
  Reused CI Pester evidence links to the original fresh job and cannot satisfy
  either release verification leg. Release verification always runs fresh.
  Match the report artifact names to each verification job's workflow attempt;
  re-running selected jobs can leave valid evidence from different attempts.
- **Manual results and outstanding checks:** In the release-prep PR or review
  note linked to the run, record what was tested, edition/version and Windows
  build, source SHA or asset hash, and pass/fail/not-run with reason. Record
  interactive `-Confirm` on both editions, help rendering, and any applicable
  [interactive wake checks](../verification/test-strategy.md#interactive-windows-wake-lifecycle-check).
  List outstanding checks explicitly (or `None`); review them before tagging
  and before publication. The job summary does not attest to manual results.

### Verify downloaded assets before running or extracting them

Download `SHA256SUMS.txt`, `SHA256SUMS.txt.sigstore.json`, and the asset you intend to use (the installer or ZIP) from the same release. In that directory, run the following in PowerShell with Cosign v3 installed. Set `$tag` to the exact release tag, including any prerelease suffix. Older releases without the bundle cannot be verified this way.

```powershell
$tag = 'vX.Y.Z' # Replace with the expected release tag.
$identity = "https://github.com/mamanakis/PS-Tools/.github/workflows/release.yml@refs/tags/$tag"
cosign verify-blob --bundle './SHA256SUMS.txt.sigstore.json' --certificate-identity $identity `
    --certificate-oidc-issuer 'https://token.actions.githubusercontent.com' './SHA256SUMS.txt'
if ($LASTEXITCODE -ne 0) { throw 'Release signature verification failed.' }

$signedSums = Get-Content -LiteralPath './SHA256SUMS.txt' -ErrorAction Stop
$assetNames = @('Install-PSAwake.ps1') # For the ZIP, use @("PSAwake-$tag.zip").
foreach ($name in $assetNames) {
    $hash = (Get-FileHash -LiteralPath "./$name" -Algorithm SHA256 -ErrorAction Stop).Hash.ToLowerInvariant()
    if ($signedSums -cnotcontains "$hash  $name") { throw "Checksum mismatch for $name." }
}
```

Cosign verifies the authenticity of the checksum file; it does not replace Authenticode or satisfy PowerShell's `AllSigned` execution policy.

---

## 4. Advisory Checks and Action Update Review

- **Review findings in Actions.** Open the relevant **PSAwake CI** run and use the **Summary** for the three advisory outcomes and Trivy's aggregate suspected-secret count. Open the zizmor annotations or Pinact job log for details. Investigate suspected secrets privately; do not paste findings or matched text into issues. An advisory check is not a required merge or release gate. A failed audit step is not a clean scan: determine whether it reported findings or failed to complete.
- **Run on demand.** Once the workflows are on the default branch, open **Actions**, select **PSAwake Security Scan**, **PSAwake Workflow Security Audit**, or **PSAwake Action Pin Audit**, and select **Run workflow**.
- **Review Dependabot PRs before merging.** Confirm that the new full-length SHA matches the intended upstream version comment and review the release notes. Dependabot applies a 14-day cooldown to routine version updates, not security updates. Pinact also reports on age, but neither mechanism enforces a merge-time wait for manual updates. If a strict wait is needed, check the upstream publication date before adopting a version; a tag or commit timestamp is not necessarily that date.
- **Maintain the Trivy CLI separately.** Update `TRIVY_VERSION` and `TRIVY_CHECKSUMS_SHA256` together from the publisher's release; the workflow verifies the checksum manifest and the archive before running the scanner. Smoke-test the updated workflow manually. Dependabot manages `uses:` references, not this binary pin.

---

## Related Documents

- [GitHub Automation Architecture](../architecture/system-architecture.md#6-local-build--cicd-pipeline-architecture)
- [Coding Standards](coding-standards.md)
- [Verification & Test Strategy](../verification/test-strategy.md)
- [Changelog (`CHANGELOG.md`)](../../CHANGELOG.md)
