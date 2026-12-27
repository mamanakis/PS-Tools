# Repository Tools

Run these contributor tools from the checkout root unless noted. None is needed
by users of the installed PSAwake module. Use Git, Python 3.10+ on `PATH` for
Python checks, and the PowerShell tool versions pinned in
[`PSAwake.BuildSettings.psd1`](../../PSAwake.BuildSettings.psd1).

| Tool | How to use it | When it runs |
| --- | --- | --- |
| [`Test-PSAwakeStagedFormatting.ps1`](../../tools/Test-PSAwakeStagedFormatting.ps1) | `pwsh -NoProfile -File ./tools/Test-PSAwakeStagedFormatting.ps1`. Enable the optional hook with `git config core.hooksPath .githooks`. | Checks indexed PowerShell targets with the pinned formatter and indexed workflow YAML with the checkout's Python checker. Does not change the worktree or index. Python is required by the hook only when workflow files are staged. |
| [`Test-PSAwakeInstallerAcceptance.ps1`](../../tools/Test-PSAwakeInstallerAcceptance.ps1) | See [Run installer acceptance locally](#run-installer-acceptance-locally). | Shared runner for CI and release. Selects pinned Pester, writes NUnit XML, and requires all discovered acceptance cases to pass. |
| [`psawake_check_docs_links.py`](../../tools/psawake_check_docs_links.py) | `python tools/psawake_check_docs_links.py`; for release contents: `python tools/psawake_check_docs_links.py --package-root PATH`. | CI checks tracked Markdown; release checks the staged and extracted ZIP directory containing `README.md`. Checkout mode uses index path names and working-tree Markdown: stage new paths before running. Checks local paths and common Markdown heading anchors, not external URLs. |
| [`psawake_check_workflows.py`](../../tools/psawake_check_workflows.py) | `python tools/psawake_check_workflows.py` or pass individual `.yml`/`.yaml` paths. Optional `--fix` rewrites suggested context-name typos without changing the BOM or line endings; review the diff. | CI and the optional hook invoke it read-only. The local build also runs it if Python and the checker are on hand. It checks common expression context errors, not every YAML or Actions semantic rule. |
| [`psawake_ci_evidence.py`](../../tools/psawake_ci_evidence.py) | CI-only: `python tools/psawake_ci_evidence.py {probe,record} {pwsh7,winps51}` for the matrix; `python tools/psawake_ci_evidence.py publish` for the recorder. Use offline fixtures locally. | `record` writes a fresh receipt, `publish` captures the open PR and both ZIPs for signing, and `probe` verifies signed evidence for the exact candidate. Missing or failed lookup leaves Pester enabled. See [Evidence policy](contributor-workflow.md#pester-evidence-reuse-on-pushes-to-main) for controls. |
| [`Invoke-PSAwakeWorkflow.ps1`](../../tools/Invoke-PSAwakeWorkflow.ps1) | `./tools/Invoke-PSAwakeWorkflow.ps1 -Action Plan` for a local read-only snapshot. See the [Contributor Workflow](contributor-workflow.md) for previews and required inputs. | Optional contributor/maintainer helper. Uses Git locally and authenticated `gh` for GitHub actions. |
| [`Invoke-PSAwakeWorkflowGuide.ps1`](../../tools/Invoke-PSAwakeWorkflowGuide.ps1) | Invoke via `./tools/Invoke-PSAwakeWorkflow.ps1 -Action Guide -GuidePhase Feature`; other phases are `ReleasePrep` and `Rehearsal`. | Internal interactive helper, not a separate entry point. |

## Test suites

| Suite | How to run it | Purpose |
| --- | --- | --- |
| [`tests/powershell/`](../../tests/powershell/) | `./Invoke-Build.ps1` selects the runtime, status, and tooling suites listed in `PSAwake.BuildSettings.psd1`. | Ordinary unit and integration tests for contributors, CI, and release verification. |
| [`PSAwake.Installer.Tests.ps1`](../../tests/acceptance/PSAwake.Installer.Tests.ps1) | Use the shared runner below; it supplies the Pester container data. | CI and release verification each run it on Windows against their exact built installer in both PowerShell editions. It uses a sandbox and exercises real Win32 power requests in the test process. |
| [`test_psawake_tools.py`](../../tests/python/test_psawake_tools.py) | `python -B -m unittest discover -s tests/python` | CI runs offline evidence, link, workflow, and Git/PowerShell fixtures. PowerShell fixtures run on Windows and require both `pwsh` and `powershell`. |

## Run installer acceptance locally

Use a fresh disposable Windows PowerShell process (`pwsh -NoProfile` or
`powershell -NoProfile`). Build the installer first with `Invoke-Build.ps1`, or
use the exact installer from the release build and verify its SHA-256 against
trusted build evidence first. Run the following from the checkout root in each edition:

```powershell
$version = (Import-PowerShellDataFile -LiteralPath './PSAwake.psd1').ModuleVersion
./tools/Test-PSAwakeInstallerAcceptance.ps1 -InstallerPath './dist/Install-PSAwake.ps1' `
    -Version $version -ReportPath "./test-results-acceptance-$($PSVersionTable.PSEdition).xml"
```

Add `-InstallTools` to install missing pinned Pester. If testing an artifact from
another revision, use the acceptance suite and expected version from that revision.

## Updated names

Update local aliases and automation that still use `Test-StagedFormatting.ps1`,
`PSAwake.Release.Tests.ps1`, `check_docs_links.py`, `check_workflows.py`, or
`test_psawake_ci_evidence.py`. The table above lists their replacements. The
repository's hook, workflows, build settings, and tests already use the new names.
