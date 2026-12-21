# PSAwake — Installation & Enterprise Deployment Guide

`PSAwake` requires **zero external dependencies** and **no Administrator privileges** for standard user installations (`-Scope CurrentUser`). It supports both **Windows PowerShell 5.1 (`Desktop`)** and **PowerShell 7+ (`Core`)**.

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

# Uninstall cleanly (removes module directories and strips only the managed $PROFILE block)
.\dist\Install-PSAwake.ps1 -Uninstall
```

### `Install-PSAwake.ps1` Parameter Reference

| Parameter | Values / Default | Purpose |
|---|---|---|
| `-Edition` | `'All'` (default), `'Desktop'`, `'Core'` | Installs into Windows PowerShell 5.1, PowerShell 7+, or both. |
| `-Scope` | `'CurrentUser'` (default), `'AllUsers'` | `CurrentUser` installs under `Documents` (unprivileged); `AllUsers` installs under `Program Files` (requires Administrator elevation). |
| `-DocumentsRoot` | User `MyDocuments` | Overrides the user `Documents` root for sandboxed, redirected-folder, or test deployments. |
| `-AddPromptBadge` | `switch` | Idempotently inserts/updates the managed `# >>> PSAwake Prompt Indicator >>>` block in target `$PROFILE` files (`CurrentUser` scope). |
| `-NoImport` | `switch` | Stages and SHA-256-verifies module files on disk without importing `PSAwake` or invoking `Get-AwakeStatus`. |
| `-Uninstall` | `switch` | Removes `PSAwake` module folders and removes only the managed `$PROFILE` prompt block, preserving custom user lines. |
| `-WhatIf` / `-Confirm` | `switch` | Previews or confirms all filesystem and `$PROFILE` operations without modifying disk. |

### Transactional Staging & Integrity Verification

During installation, `Install-PSAwake.ps1`:

1. Stages all 5 files (`PSAwake.psd1`, `PSAwake.psm1`, `PSAwake.Types.ps1xml`, `PSAwake.Format.ps1xml`, and `en-US\about_PSAwake.help.txt`) into a temporary `.staging-<version>-<guid>` directory encoded as UTF-8 with BOM (`EF BB BF`) + CRLF.
2. Computes the SHA-256 hash of every staged file on disk and verifies it against the embedded build-time checksum.
3. Validates the staged module manifest with `Test-ModuleManifest`.
4. Atomically swaps the staging directory into `PSAwake\<Version>` (backing up any prior installation to `.backup-*` and rolling back automatically if the swap fails).

---

## 3. Enterprise `AllSigned` Code-Signing Workflow

On an endpoint that enforces `AllSigned`, Cosign does not replace Authenticode. The bootstrap and installer each need a trusted Authenticode signature before you run them there. Follow your organization's approval and code-signing procedures; verify the original release bytes before any local signing. `-NoImport` skips the import, but does not bypass execution policy or the installer's manifest validation. If policy blocks staging, use the verified ZIP and your organization's approved staging and signing process instead.

```powershell
# 1. Run the verified, Authenticode-signed installer without importing the module
.\Install-PSAwake.ps1 -Edition All -NoImport

# 2. Sign the PowerShell module and XML files with your code-signing certificate
$cert = Get-Item -LiteralPath 'Cert:\CurrentUser\My\<APPROVED_CODE_SIGNING_THUMBPRINT>' -ErrorAction Stop
$modPaths = @(
    "$HOME\Documents\WindowsPowerShell\Modules\PSAwake\2.3.0",
    "$HOME\Documents\PowerShell\Modules\PSAwake\2.3.0"
)
foreach ($dir in $modPaths) {
    Get-ChildItem -LiteralPath $dir -Include '*.psd1', '*.psm1', '*.ps1xml' -Recurse |
        Set-AuthenticodeSignature -Certificate $cert
}

# 3. Import and verify
Import-Module -Name PSAwake -Force
Get-AwakeStatus
```

---

## 4. Manual Archive / Repository Copy

If deploying from a [verified release ZIP](../governance/release-process.md#verify-downloaded-assets-before-running-or-extracting-them), extract it and run the commands from its `PSAwake/<Version>` directory. For a direct copy, run them from a trusted source checkout:

```powershell
$modDir = Join-Path ($env:PSModulePath -split ';' | Select-Object -First 1) 'PSAwake\2.3.0'
New-Item -Path $modDir -ItemType Directory -Force | Out-Null
Copy-Item -LiteralPath .\PSAwake.psd1, .\PSAwake.psm1, .\PSAwake.Types.ps1xml, .\PSAwake.Format.ps1xml -Destination $modDir -Force
Copy-Item -LiteralPath .\en-US -Destination $modDir -Recurse -Force
Import-Module -Name PSAwake -Force
```

---

## 5. `$PROFILE` Live Prompt Indicator

Passing `-AddPromptBadge` to `Install-PSAwake.ps1` (or adding the snippet below manually to `$PROFILE`) renders a green `[AWAKE]` or `[AWAKE+DISP]` prefix whenever a `PSAwake` lock is active in the current session, and leaves your prompt untouched otherwise:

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
