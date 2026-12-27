# Support

## Documentation

Before opening an issue, please check the existing documentation:

- [README.md](README.md) — quick start, overview, and documentation map
- [User Guide](docs/operations/user-guide.md) — complete cmdlet reference, ETS properties, and pipeline recipes
- [Installation & Deployment](docs/operations/installation-and-deployment.md) — verified release install, offline `Install-PSAwake.ps1`, and `AllSigned` workflows
- [Troubleshooting](docs/operations/troubleshooting.md) — GPO lock screens, lid-close sleep, `powercfg /requests`, brokered launch tracking, and error codes
- [Documentation Index](docs/README.md) — full architecture, requirements, and verification docs
- Built-in help in PowerShell:

```powershell
Get-Help about_PSAwake
Get-Help Start-Awake -Full
Get-Help Invoke-WithAwake -Full
Get-Help Get-AwakeStatus -Full
```

For shortcut/URI issues, report process names, relative timing, and whether the client process exits on disconnect. Remove private URIs, command lines, account names, and other unnecessary data from logs and transcripts before sharing.

## Where to Go

| Need | Where to Go |
| --- | --- |
| Bug report | [Open a Bug Report](https://github.com/mamanakis/PS-Tools/issues/new?template=bug_report.md) |
| Feature request | [Open a Feature Request](https://github.com/mamanakis/PS-Tools/issues/new?template=feature_request.md) |
| General question | [Open an Issue](https://github.com/mamanakis/PS-Tools/issues) |
| Security vulnerability | [Report Privately via GitHub Security Advisories](https://github.com/mamanakis/PS-Tools/security/advisories/new) |

## Maintenance Note

`PSAwake` is maintained by a single maintainer on a best-effort basis. Including your PowerShell version (`$PSVersionTable.PSVersion`), Windows version, and exact command output helps speed up troubleshooting.
