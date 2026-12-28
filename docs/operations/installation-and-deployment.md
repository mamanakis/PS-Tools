# PSAwake — Installation & Enterprise Deployment Guide

PSAwake supports **Windows PowerShell 5.1 (`Desktop`)** and **PowerShell 7 (`Core`)**. The installed module has no external runtime dependencies and `-Scope CurrentUser` does not require Administrator privileges. Verification of release downloads requires Cosign v3; the already-verified offline installer does not.

---

## 1. Verified Release Install

Review [`Install-PSAwakeVerified.ps1`](../../Install-PSAwakeVerified.ps1) in a trusted checkout before running it. Install Cosign v3 from a trusted source and make `cosign.exe` available on `PATH`. Do not pipe the bootstrap or release installer into `Invoke-Expression`; that would execute downloaded code before you verify it.

```powershell
.\Install-PSAwakeVerified.ps1 -VerifyOnly
.\Install-PSAwakeVerified.ps1
```

The bootstrap resolves the latest stable tag once (or accepts `-Tag vX.Y.Z`), downloads the checksum manifest and Sigstore bundle for that tag, and verifies the exact `release.yml` signer identity and GitHub issuer. It then verifies the tagged installer's SHA-256 and prints links and the digest. It stops on missing or invalid evidence. Type `INSTALL` to stage the verified module for the current user without importing it or editing `$PROFILE`.

Do not treat a hash fetched from the same unreviewed source as an independent check of the bootstrap. To use the `irm` one-liner below from a separate folder, first set `$reviewedUrl` to the bootstrap's raw URL at a reviewed full commit SHA and `$trustedSha256` to the independently obtained SHA-256 of those exact downloadable bytes. This writes a new temporary file and uses PowerShell's normal script execution checks.

```powershell
& { $p = Join-Path ([IO.Path]::GetTempPath()) ("PSAwake-" + [guid]::NewGuid() + ".ps1"); try { irm $reviewedUrl -UseBasicParsing -OutFile $p -ErrorAction Stop; if ((Get-FileHash -LiteralPath $p -Algorithm SHA256 -ErrorAction Stop).Hash -ne $trustedSha256) { throw 'Bootstrap hash mismatch' }; & $p } finally { Remove-Item -LiteralPath $p -Force -ErrorAction SilentlyContinue } }
```

To download and verify assets yourself, follow the [manual Sigstore verification procedure](../governance/release-process.md#verify-downloaded-assets-before-running-or-extracting-them).

---

## 2. Offline / Air-Gapped Workstation Deployment (`Install-PSAwake.ps1`)

Download `Install-PSAwake.ps1`, `SHA256SUMS.txt`, and `SHA256SUMS.txt.sigstore.json` for the same exact GitHub release and [verify them before running the installer](../governance/release-process.md#verify-downloaded-assets-before-running-or-extracting-them). For an offline target, verify the assets before transfer and recheck the transferred installer against the authenticated digest. Alternatively, compile it using `Build-PSAwakeInstaller.ps1` from a trusted, reviewed source checkout:

```powershell
# Optional: compile .\dist\Install-PSAwake.ps1 from source
.\Build-PSAwakeInstaller.ps1

# Preview planned installation paths without touching disk
.\dist\Install-PSAwake.ps1 -AddPromptBadge -WhatIf

# Install for CurrentUser (PS 5.1 + PS 7+) and configure the $PROFILE prompt badge
.\dist\Install-PSAwake.ps1 -AddPromptBadge

# Preview removal of ALL installed PSAwake versions for the selected editions and scope
.\dist\Install-PSAwake.ps1 -Uninstall -WhatIf

# Uninstall after reviewing the preview
.\dist\Install-PSAwake.ps1 -Uninstall
```

### `Install-PSAwake.ps1` Parameter Reference

| Parameter | Values / Default | Purpose |
|---|---|---|
| `-Edition` | `'All'` (default), `'Desktop'`, `'Core'` | Installs into Windows PowerShell 5.1, PowerShell 7+, or both. |
| `-Scope` | `'CurrentUser'` (default), `'AllUsers'` | `CurrentUser` installs under `Documents` (unprivileged); `AllUsers` installs under `Program Files` (requires Administrator elevation). |
| `-DocumentsRoot` | User `MyDocuments` | Overrides the CurrentUser `Documents` root for sandboxed, redirected-folder, or test deployments. Relative paths resolve from the current PowerShell filesystem location. |
| `-AddPromptBadge` | `switch` | Idempotently inserts/updates the managed `# >>> PSAwake Prompt Indicator >>>` block in target `$PROFILE` files (`CurrentUser` scope). |
| `-NoImport` | `switch` | Stages and SHA-256-verifies module files on disk without importing `PSAwake` or invoking `Get-AwakeStatus`. |
| `-Uninstall` | `switch` | Removes all PSAwake versions under the selected edition and scope. Removes only the managed `$PROFILE` prompt block from approved CurrentUser profiles. |
| `-WhatIf` / `-Confirm` | `switch` | `-WhatIf` previews without writes. `-Confirm` asks before each edition and profile change; declining an installation skips its badge and excludes it from import. |

### Transactional Staging & Integrity Verification

During installation, `Install-PSAwake.ps1`:

1. Stages all six files (`PSAwake.psd1`, `PSAwake.psm1`, `PSAwake.Worker.ps1`, `PSAwake.Types.ps1xml`, `PSAwake.Format.ps1xml`, and `en-US\about_PSAwake.help.txt`) into a temporary `.staging-<version>-<guid>` directory encoded as UTF-8 with BOM (`EF BB BF`) + CRLF.
2. Computes the SHA-256 hash of every staged file on disk and verifies it against the embedded build-time checksum.
3. Validates the staged module manifest with `Test-ModuleManifest`.
4. Renames any prior copy of the version to `.backup-*`, then renames the staging directory to `PSAwake\<Version>`. If activation fails after the backup, the installer attempts to restore the prior version. The two renames are not a single atomic swap.

Only the verified staging-to-version rename is retried, up to three times (100, 250, and 500 ms) for Windows access-denied, sharing, or lock errors while the staging directory remains present and the destination is absent. Permanent denials still fail; the installer does not change permissions, skip verification, or replace an occupied destination during the retry.

Activation and rollback apply **per edition**, not to the entire `-Edition All` run. If activation fails, earlier editions remain installed and profile edits and automatic import are not attempted. After the module installs complete, optional profile edits run separately; a profile edit failure is warned about, does not roll back the modules, and does not prevent the other edition's profile edit. Fix the reported profile path and rerun if needed.

Automatic import is deferred if a loaded PSAwake module has a wake request or pending restoration on the calling thread, or its status cannot be checked. Use `-NoImport` for explicit staging, and import the updated module in a fresh PowerShell session after the wake workload finishes.

Uninstall removes approved module trees before editing approved profiles. If a module loaded from the selected installation has an active or restore-pending wake request on the calling thread, or its status cannot be checked, uninstall leaves that edition's files and profile unchanged and warns. Retry from a fresh PowerShell session after the wake workload finishes. If a profile cannot be updated, uninstall warns and continues with other eligible profiles. You can rerun `-Uninstall` after fixing the profile problem even if the module files are already gone.

If rollback also fails, the error includes both failures and the expected backup path. Inspect and preserve the backup before retrying. Do not use `-Uninstall` to recover it: uninstall removes the selected PSAwake module tree, including any backup folders.

---

## 3. Enterprise `AllSigned` Code-Signing Workflow

For an endpoint that enforces `AllSigned`, use the [verified release ZIP](../governance/release-process.md#verify-downloaded-assets-before-running-or-extracting-them). Verify the original ZIP **before** extracting or signing it. Cosign authenticates the release checksum manifest; it does not replace Authenticode. The bootstrap and installer also require a trusted Authenticode signature to run under `AllSigned`. The installer's `-NoImport` switch still runs `Test-ModuleManifest` on the staged payload, so signing only the installer does not make it a substitute for staging and signing the ZIP contents.

Extract the verified ZIP to a controlled staging directory. In its `PSAwake/<Version>` directory, set `$cert` to your organization's approved code-signing certificate, then sign and validate the module files before deployment:

```powershell
$stage = (Get-Location).ProviderPath
foreach ($file in @('PSAwake.psd1', 'PSAwake.psm1', 'PSAwake.Worker.ps1', 'PSAwake.Types.ps1xml', 'PSAwake.Format.ps1xml')) {
    $path = Join-Path -Path $stage -ChildPath $file
    $signature = Set-AuthenticodeSignature -LiteralPath $path -Certificate $cert -HashAlgorithm SHA256 -ErrorAction Stop
    if ($signature.Status -ne 'Valid') { throw "Signing failed for $path ($($signature.Status))." }
}
$manifest = Join-Path -Path $stage -ChildPath 'PSAwake.psd1'
Test-ModuleManifest -Path $manifest -ErrorAction Stop
```

Deploy the signed version directory, including `en-US`, through your organization's approved process. On the target, import the deployed manifest under the enforced policy and check `Get-AwakeStatus` in each supported PowerShell edition you deploy. The manual copy example below is for environments that do not require this signing workflow.

Do not pass `-AddPromptBadge` on an `AllSigned` endpoint. Profile edits can invalidate existing signatures, and signed profiles are skipped. Manage the prompt separately through your normal approval and signing process.

---

## 4. Manual Archive / Repository Copy

In a fresh PowerShell session, run the commands from the `PSAwake/<Version>` directory extracted from a [verified release ZIP](../governance/release-process.md#verify-downloaded-assets-before-running-or-extracting-them), or from a trusted source checkout. If replacing an existing deployment, let active PSAwake workloads finish first.

```powershell
$version = (Import-PowerShellDataFile -LiteralPath .\PSAwake.psd1).ModuleVersion
$documents = [Environment]::GetFolderPath('MyDocuments')
$editionDir = if ($PSEdition -eq 'Core') { 'PowerShell' } else { 'WindowsPowerShell' }
$modDir = Join-Path -Path $documents -ChildPath "$editionDir\Modules\PSAwake\$version"
New-Item -Path $modDir -ItemType Directory -Force | Out-Null
Copy-Item -LiteralPath .\PSAwake.psd1, .\PSAwake.psm1, .\PSAwake.Worker.ps1, .\PSAwake.Types.ps1xml, .\PSAwake.Format.ps1xml -Destination $modDir -Force -ErrorAction Stop
Copy-Item -LiteralPath .\en-US -Destination $modDir -Recurse -Force -ErrorAction Stop
Import-Module -Name (Join-Path -Path $modDir -ChildPath 'PSAwake.psd1') -ErrorAction Stop
```

---

## 5. `$PROFILE` Live Prompt Indicator

Passing `-AddPromptBadge` to `Install-PSAwake.ps1` (or adding the snippet below manually to `$PROFILE`) renders a green `[AWAKE]` or `[AWAKE+DISP]` prefix whenever a `PSAwake` lock is active in the current session, and leaves your prompt unchanged when the badge is inactive.

Profile writes preserve the supported original encoding and content outside the managed block. PSAwake atomically replaces existing profiles and retains a sibling `*.psawake-*.bak` copy; no backup is made for a no-op. Supported encodings are UTF-8 (with or without BOM) and BOM-marked UTF-16 or UTF-32. Linked, signed, undecodable, or ambiguously marked profiles are left unchanged with a warning. The installer also skips an edit if the current profile or the proposed result does not parse in the PowerShell edition running the installer. If a profile uses syntax specific to the other edition, retry for that edition from its own PowerShell host. A legacy badge may leave its surrounding blank lines in place because their ownership cannot be established safely.

Manual snippet (subject to local execution policy):

```powershell
# >>> PSAwake Prompt Indicator >>>
if (-not (Test-Path Variable:\Global:__OriginalPrompt)) {
    $global:__OriginalPrompt = $function:prompt
}
function global:prompt {
    try {
        $st = Get-AwakeStatus -ErrorAction SilentlyContinue
        if ($st -and $st.IsSessionActive -and $st.PromptBadge) {
            Write-Host "$($st.PromptBadge) " -NoNewline -ForegroundColor Green
        }
    }
    catch {}
    & $global:__OriginalPrompt
}
# <<< PSAwake Prompt Indicator <<<
```

---

## Related Documents

- [User Guide & Command Reference](user-guide.md)
- [Troubleshooting](troubleshooting.md)
- [Security Policy (`SECURITY.md`)](../../SECURITY.md)
