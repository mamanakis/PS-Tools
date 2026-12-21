# PSAwake __PSAWAKE_PACKAGE_VERSION__ — Windows module ZIP

This ZIP contains the versioned Windows PowerShell 5.1 / PowerShell 7 module. It does not contain the source checkout, build scripts, or verified-install bootstrap.

1. Verify the ZIP against the signed checksum manifest **before** extracting or importing it. See [manual Sigstore verification](https://github.com/mamanakis/PS-Tools/blob/__PSAWAKE_SOURCE_REF__/docs/governance/release-process.md#verify-downloaded-assets-before-running-or-extracting-them).
2. Extract it, open PowerShell in the `PSAwake/__PSAWAKE_PACKAGE_VERSION__` directory, and import the extracted manifest:

   ```powershell
   Import-Module .\PSAwake.psd1 -ErrorAction Stop
   Get-Help about_PSAwake
   Get-AwakeStatus
   ```

3. For persistent installation or managed endpoints, follow the [deployment guide for this source revision](https://github.com/mamanakis/PS-Tools/blob/__PSAWAKE_SOURCE_REF__/docs/operations/installation-and-deployment.md). Cosign verification does not replace Authenticode under `AllSigned`.

See the included [PowerShell help](en-US/about_PSAwake.help.txt), [changelog](CHANGELOG.md), and [license](LICENSE). For source tools or the verified-install bootstrap, use the [source checkout](https://github.com/mamanakis/PS-Tools/tree/__PSAWAKE_SOURCE_REF__).
