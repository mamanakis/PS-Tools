# PSAwake — Versioning & Release Process

This document describes how versions, changelogs, local verification gates, and automated GitHub Releases are managed in **PSAwake**.

---

## 1. Semantic Versioning & Tagging Policy

`PSAwake` adheres strictly to [Semantic Versioning 2.0.0](https://semver.org/spec/v2.0.0.html) (`MAJOR.MINOR.PATCH`):

- **MAJOR (`X.0.0`):** Breaking changes to exported cmdlet parameters, error IDs, output types, or minimum PowerShell version.
- **MINOR (`2.X.0`):** Backwards-compatible new features, switches, ETS properties, or packaging capabilities.
- **PATCH (`2.2.X`):** Backwards-compatible bug fixes, security hardening, and documentation/help improvements.
- **Pre-Releases (`vX.Y.Z-rc.1`):** Supported by `.github/workflows/release.yml`; automatically marked `--prerelease` on GitHub Releases while verifying `ModuleVersion == X.Y.Z` in `PSAwake.psd1`.

---

## 2. Pre-Release Checklist (Maintainer)

Before creating a release tag, complete and commit the following updates on `main`:

1. **Bump Manifest Metadata (`PSAwake.psd1`):**
   - Update `ModuleVersion = 'X.Y.Z'`.
   - Update `PrivateData.PSData.ReleaseNotes` with a concise summary for `vX.Y.Z`.
2. **Update Documentation & `CHANGELOG.md`:**
   - Move items under `## [Unreleased]` in [CHANGELOG.md](../../CHANGELOG.md) into a dated section header matching `## [X.Y.Z] - YYYY-MM-DD` (following [Keep a Changelog](https://keepachangelog.com/en/1.1.0/)).
   - Update the `[Unreleased]` and `[X.Y.Z]` comparison links at the bottom of `CHANGELOG.md`.
   - Update version references in `docs/` if public contracts changed.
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

Pushing a `v*` tag triggers `.github/workflows/release.yml`, which executes two sequential stages:

### Stage 1: `verify` (`contents: read`)
- Validates that the Git tag matches `^v(?<ver>\d+\.\d+\.\d+)(?<pre>-.+)?$` and that `<ver>` equals `PSAwake.psd1` `ModuleVersion`.
- Runs `PSScriptAnalyzer` (`1.25.0`) across the release lint targets, including the verified bootstrap, with zero warnings allowed.
- Runs the full `Pester` (`6.3.0`) suite on both **PowerShell 7 (`pwsh`)** and **Windows PowerShell 5.1 (`powershell`)**.

### Stage 2: `publish` (`environment: release`, `contents: write`, `id-token: write`)
- Protected by the GitHub `release` environment approval gate.
- Compiles `dist\Install-PSAwake.ps1` via `Build-PSAwakeInstaller.ps1` and smoke-tests `-AddPromptBadge -WhatIf` and `-Edition Core`.
- Packages the versioned archive `PSAwake-vX.Y.Z.zip` containing `PSAwake/<Version>/{PSAwake.psd1, PSAwake.psm1, PSAwake.Types.ps1xml, PSAwake.Format.ps1xml, en-US/about_PSAwake.help.txt, README.md, LICENSE, CHANGELOG.md}`.
- Generates `SHA256SUMS.txt` covering both `Install-PSAwake.ps1` and `PSAwake-vX.Y.Z.zip`.
- Uses the pinned `sigstore/cosign-installer` action and its default Cosign CLI. Signs `SHA256SUMS.txt` with GitHub Actions OpenID Connect and verifies the signature against the exact `release.yml` tag identity before publishing. Signing or verification failure blocks publication. The release includes `SHA256SUMS.txt.sigstore.json`.
- Extracts the `## [X.Y.Z]` release notes section from `CHANGELOG.md`, appends the SHA-256 checksum block, and idempotently creates or updates the GitHub Release via `gh release`.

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

- **Review findings in Actions.** Use the Trivy run **Summary**, zizmor check annotations, and the Pinact job log. An advisory check is not a required merge or release gate. A failed audit step is not a clean scan: determine whether it reported findings or failed to complete.
- **Run on demand.** Once the workflows are on the default branch, open **Actions**, select **PSAwake Security Scan**, **PSAwake Workflow Security Audit**, or **PSAwake Action Pin Audit**, and select **Run workflow**.
- **Review Dependabot PRs before merging.** Confirm that the new full-length SHA matches the intended upstream version comment and review the release notes. Dependabot applies a 14-day cooldown to routine version updates, not security updates. Pinact also reports on age, but neither mechanism enforces a merge-time wait for manual updates. If a strict wait is needed, check the upstream publication date before adopting a version; a tag or commit timestamp is not necessarily that date.
- **Maintain the Trivy CLI separately.** Update `TRIVY_VERSION` and `TRIVY_CHECKSUMS_SHA256` together from the publisher's release; the workflow verifies the checksum manifest and the archive before running the scanner. Smoke-test the updated workflow manually. Dependabot manages `uses:` references, not this binary pin.

---

## Related Documents

- [GitHub Automation Architecture](../architecture/system-architecture.md#6-local-build--cicd-pipeline-architecture)
- [Coding Standards](coding-standards.md)
- [Verification & Test Strategy](../verification/test-strategy.md)
- [Changelog (`CHANGELOG.md`)](../../CHANGELOG.md)
