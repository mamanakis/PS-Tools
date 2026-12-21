# PSAwake — Installation & Enterprise Deployment Guide

`PSAwake` requires **zero external dependencies** and **no Administrator privileges** for standard user installations (`-Scope CurrentUser`). It supports both **Windows PowerShell 5.1 (`Desktop`)** and **PowerShell 7+ (`Core`)**.

---

## 1. Quick Web Install (`irm | iex`)

Install the latest release directly from GitHub Releases in Windows PowerShell 5.1 or PowerShell 7+. The installer runs inside an isolated `& { ... }` scope ([ADR-003](../architecture/adr/ADR-003-single-quoted-installer-packaging.md)) so internal variables and `$ErrorActionPreference` never leak into your session:

```powershell
# Default CurrentUser install across Windows PowerShell 5.1 and PowerShell 7+
irm https://github.com/mamanakis/PS-Tools/releases/latest/download/Install-PSAwake.ps1 | iex

# Install with the live $PROFILE prompt badge enabled
& ([scriptblock]::Create((irm https://github.com/mamanakis/PS-Tools/releases/latest/download/Install-PSAwake.ps1))) -AddPromptBadge
```

---

## 2. Offline / Air-Gapped Workstation Deployment (`Install-PSAwake.ps1`)

Download `Install-PSAwake.ps1` (and `SHA256SUMS.txt`) from GitHub Releases, or compile it directly from repository source using `Build-PSAwakeInstaller.ps1`:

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

In hardened environments enforcing `Set-ExecutionPolicy AllSigned`, use `-NoImport` so module files can be signed with your organization's internal Authenticode certificate before PowerShell loads them:

```powershell
# 1. Stage and verify module files on disk without importing
.\Install-PSAwake.ps1 -Edition All -NoImport

# 2. Sign the PowerShell module and XML files with your code-signing certificate
$cert = Get-ChildItem Cert:\CurrentUser\My -CodeSigningCert | Select-Object -First 1
$modPaths = @(
    "$HOME\Documents\WindowsPowerShell\Modules\PSAwake\2.2.0",
    "$HOME\Documents\PowerShell\Modules\PSAwake\2.2.0"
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

If deploying from a release `.zip` (`PSAwake-v2.2.0.zip`) or directly from a Git checkout:

```powershell
$modDir = Join-Path ($env:PSModulePath -split ';' | Select-Object -First 1) 'PSAwake\2.2.0'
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
