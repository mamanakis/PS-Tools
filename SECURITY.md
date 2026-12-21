# Security Policy

## Supported Versions

Only the latest minor release of `PSAwake` receives security updates.

| Version | Supported |
| --- | --- |
| 2.5.x | Yes, once the stable 2.5.0 release is published |
| 2.4.x | Until the stable 2.5.0 release is published |
| < 2.4.0 | No |

## Reporting a Vulnerability

Please **do not** report security vulnerabilities through public GitHub issues.

Instead, submit a private report through GitHub Security Advisories:

- [Report a vulnerability](https://github.com/mamanakis/PS-Tools/security/advisories/new)

When submitting a report, please include:

- A clear description of the vulnerability and its potential impact.
- Steps to reproduce the issue.
- Your Windows version, PowerShell version (`$PSVersionTable.PSVersion`), and `PSAwake` version.
- Any suggested fix or mitigation, if known.

## Response Expectations

This project is maintained by a single maintainer on a best-effort basis:

- **Acknowledgement:** Within 7 days of your report.
- **Triage & Updates:** You will receive updates in the private advisory thread as the issue is investigated and patched.
- **Disclosure:** Coordinated disclosure after a fix is released.

## Security Model Notes

- `PSAwake` uses official Windows Win32 APIs (`kernel32.dll` and `powrprof.dll`) without requiring Administrator privileges.
- The offline installer (`Install-PSAwake.ps1`) stages payloads transactionally and verifies embedded integrity using SHA-256 checksums before activating module files. Embedded hashes are not publisher authentication. See [Installation & Deployment](docs/operations/installation-and-deployment.md) for verifying the Sigstore-signed release checksum manifest and for separate enterprise `AllSigned` instructions.
