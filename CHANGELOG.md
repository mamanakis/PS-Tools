# Changelog

All notable changes to **PSAwake** will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [2.7.0] - 2026-12-27

### Added
- Run `Start-Awake` and `Invoke-WithAwake -LaunchTarget` in detached `-Background` mode, list request IDs and watched processes with `Get-AwakeStatus -Requests`, and release one with `Stop-Awake -Id` or `-Select` without stopping the target.
- Allow independent launches to track a shared existing client with `-ReuseExistingProcess`. Report each matched process name and PID on the Information stream for foreground launch waits.

### Fixed
- Keep .NET output types and named PowerShell output types in separate metadata attributes so command invocation, `-WhatIf`, and tab completion do not fail before the command runs.
- Retry the verified installer activation rename briefly for access-denied, sharing, or lock errors without changing rollback behavior.

## [2.6.1] - 2026-12-27

### Fixed
- Report previously silent Windows Terminal Services (WTS) lock-state query failures and malformed responses when using `Start-Awake -AllowDisplayOffWhileLocked`. The Verbose and Debug streams include the failure reason, buffer size when available, and Win32 error code when applicable, without changing fallback behavior or pipeline output.

## [2.6.0] - 2026-12-27

### Added
- `Invoke-WithAwake -LaunchTarget` opens Windows shortcuts (`.lnk`, `.url`, `.appref-ms`), registered protocol URIs, and detached `.exe` launchers while keeping the machine awake for the selected process identities in the caller's Windows session.
- Added bounded `-ProcessNameRegex` matching, discovery timeout and polling controls, and an opt-in graphical or console picker for ambiguous and reused instances. Tracking process exit does not guarantee detection of Remote Desktop disconnect.

## [2.5.9] - 2026-12-26

### Fixed
- Require both NUnit and JaCoCo reports from passing fresh CI Pester jobs, retain the reports by PowerShell edition and attempt, and record optional reuse receipts only after report upload succeeds.
- Run the POSIX security regression fixtures on Ubuntu and require their result in `PSAwake Required`, without moving Windows verification off Windows.

### Documentation
- Clarify that the optional Pester recorder needs both editions' receipts even though post-merge reuse is decided per edition.

## [2.5.8] - 2026-12-26

### Fixed
- Preserve Pester evidence for post-merge CI when GitHub drops the source run’s PR association. A separate workflow attests the original receipt ZIPs before merge so pushes to `main` can verify the results without a manually pinned recorder revision.
- Keep reuse opt-in and evaluate each PowerShell edition separately. Skip Pester only when the signed receipt matches the original job, exact Git tree, and toolchain. Run Pester fresh if verification fails or no matching receipt is available. Release verification is unchanged.

### Documentation
- Document the report-only rollout and how to verify both reuse and fresh-run behavior before enabling reuse.

## [2.5.7] - 2026-12-26

### Security
- Require Trivy, zizmor, and Pinact SHA/version integrity checks in CI (`PSAwake Required`) and release verification via a shared security workflow, keeping the 14-day Pinact minimum-age check advisory.

### Fixed
- Clear inherited `PSModulePath` when fingerprinting Windows PowerShell 5.1 CI Pester evidence from Python so Desktop rebuilds its default module path instead of inheriting PowerShell 7 module paths.

### Documentation
- Clarify the FR-11.1 CI job/gate layout and document the per-edition Pester evidence reuse decision flow.

## [2.5.6] - 2026-12-26

### Fixed
- Cap each timed sleep to the remaining deadline at millisecond granularity, including in lock-aware mode.
- Reject ambiguous Windows payload paths in the installer manifest before compilation.
- Stage the release ZIP from the offline installer's verified runtime payload, preserving UTF-8 BOM and CRLF for Windows PowerShell 5.1. Compare the runtime bytes in both release verification legs.
- Preserve UTF-8 BOMs and line endings when applying workflow context-name fixes.
- Defer uninstall for an edition whose loaded module still owns a wake request on the calling thread or cannot be checked.
- Recheck the watched process after querying Windows session lock state so an unlock does not re-enable display after process exit.
- Use the filename rather than the full path as the default `Invoke-WithAwake -FilePath` label.
- Leave profiles unchanged when the installer host cannot parse the original or proposed badge edit.
- Add the required Agent Skills front matter to the checked-in and exported keep-alive skill.
- Check context names on continuation lines of unquoted GitHub Actions `if:` conditions.
- Align `Get-AwakeStatus` output metadata with its documented typed object and boolean return forms.

### Changed
- Retain fresh release verification NUnit and JaCoCo reports by PowerShell edition and workflow attempt.
- Use the same exact-installer acceptance runner in CI, release verification, and local testing.

### Documentation
- Distinguish `-WhatIf` from `-Confirm`, clarify the limits of transcript protection, and use agent-export and import examples that avoid unintended overwrites or reloads.

## [2.5.5] - 2026-12-26

### Fixed
- Reject incomplete date/time values for `Start-Awake -Until` instead of silently supplying a date or time.
- Continue uninstall profile cleanup across editions when an individual profile cannot be updated.
- Preserve non-ASCII payloads in the generated Windows PowerShell 5.1 installer and reject an incomplete manifest payload inventory.
- Check folded `if:` expressions for context typos and document recovery after a failed wake-state rollback.

## [2.5.4] - 2026-12-26

### Fixed
- Forward a single `0`, `$false`, or empty string to wrapped workloads; validate and complete literal filesystem paths.
- Resolve `-Until` using the local time zone's rules at the deadline, including both occurrences of a repeated clock time.
- Keep failed acquisitions out of the wake-state stack unless restoration is pending. Sample elapsed time with remaining time; keep quiet status thread-only and report unsupported OS away-mode status as unavailable.
- Install approved module editions before optional profile edits, warn on profile failures, and defer automatic import while the loaded module owns a wake request.
- Distinguish YAML comments from script content in the workflow expression checker, including anchored run blocks.

### Changed
- Run exact-installer acceptance on both Windows PowerShell editions in CI as well as release verification. Share the runtime payload list between the offline installer and release ZIP.

## [2.5.3] - 2026-12-25

### Fixed
- Checkout wrappers no longer force-reload PSAwake while a wake request is active.
- Time-only `-Until` rolls past an elapsed spring-forward gap. A gap on the selected date still produces `InvalidDstUntilTime`.
- A final progress error no longer replaces an earlier wait failure. `Invoke-WithAwake` reports restoration without implying workload success.
- Status summaries include the operation name, and away-mode-only requests count as an active OS wake request.

### Changed
- Split contributor Pester tests by behavior and added a native process-exit case to exact-installer acceptance on both PowerShell editions on Windows.

## [2.5.2] - 2026-12-25

### Changed
- Updated `tools/Invoke-PSAwakeWorkflow.ps1`, `tools/Invoke-PSAwakeWorkflowGuide.ps1`, and the contributor agent skills to evaluate linked issues against the branch diff, propose `Closes` or `Resolves` during draft PR preview when fully resolved, and support multiple `-IssueNumber` values.

## [2.5.1] - 2026-12-25

### Added
- Interactive contributor guide and agent skill for reviewed feature issues, draft PRs, and release preparation.
- Optional contributor helper for reviewed commits, draft PRs, and release rehearsal without changing the manual workflow.
- CI records per-engine Pester evidence; maintainers can opt in to exact-match reuse on `main` after report-only validation. Release verification still runs fresh.

### Changed
- Standardized contributor tool names and updated the hook, CI, release workflow, and documentation. Draft PR writes through the helper now require the hash from an unchanged preview.
- Aligned requirements and help with fixed-duration timing and pending wake-state restoration, and consolidated the repository file map. No runtime behavior changed.
- Linked timing, wake-state recovery, and installer rollback requirements to stable Pester case IDs, distinguished fresh, reused, and manual verification evidence in PR and release reporting, and organized test suites under `tests/`.

### Fixed
- Check staged workflow YAML even when its working copy differs, and record reusable Pester coverage only from the current successful test step.

## [2.5.0] - 2026-12-21

### Added
- `Start-Awake -ProcessId` binds a foreground wake request to an existing local process without controlling it.
- `Start-Awake -DisplayOn -AllowDisplayOffWhileLocked` releases only its display request while locked and restores it on unlock if still active.

### Fixed
- Fixed-duration wake requests now use monotonic time starting at acquisition; `-Until` remains a wall-clock deadline.
- Cleanup retries once on the owning thread, keeps unresolved state visible, and restores the request before clearing progress.
- Isolated in-process build-gate tests from Pester coverage collection; real NUnit and JaCoCo report generation still runs in a separate PowerShell process.
- `Invoke-Build.ps1 -SkipStatic -PassThru` returns build metadata without running manifest validation. `Version` is null when version metadata is unavailable.
- Expanded real Windows timeout coverage and documented interactive Ctrl+C, session-lock, and process-lifetime validation.

## [2.4.0] - 2026-12-21

### Security
- **Advisory Trivy scan:** Verify the pinned scanner download and report only an aggregate count of suspected secrets in the checkout archive; no merge or release gate.
- **Release artifact integrity:** Build the installer and ZIP once, test those exact files on both Windows PowerShell engines, and sign their unchanged checksum manifest without replacing existing release assets.
- **Verified release install:** Added a small, reviewable Cosign bootstrap. The quickstart no longer executes an installer piped from a moving release URL.
- **Non-destructive agent cleanup:** `Export-AwakeAgentSkills -Clean` removes only unchanged files marked as generated at their original paths, not directories, user files, or older unmarked exports.

### Fixed
- **Installer paths and recovery:** Resolve relative source, output, and Documents paths from the PowerShell location. If activation and rollback both fail, report both errors and the backup path without deleting the backup.
- **CI report verification:** Run the tagged NUnit and JaCoCo report fixture in a separate process of the same PowerShell edition to isolate it from the outer Pester run.
- **Installer consent:** Only successfully installed editions can receive a prompt badge or be selected for import. A declined install does not import a preexisting copy.
- **Profile updates:** Keep original encoding and content outside the managed badge. Back up the profile before atomic replacement and leave ambiguous, signed, or unsupported profiles unchanged.
- **Release ZIP documentation:** Include a package-specific README with links to the exact source revision. Check local links in both the staged and extracted ZIP contents.

### Added
- **Shared verification and release acceptance:** Reuse one local/CI/release tool and coverage policy, check staged formatting without changing the Git index, verify local Markdown links, and run real Windows wake-lock and installer lifecycle tests on both release engines.
- **Repository maps:** Added Mermaid diagrams for PowerShell file relationships and repository support files, and documented the separate CI, release, and advisory security paths.
- **Advisory repository security:** Added standalone zizmor and Pinact checks and Dependabot GitHub Actions updates with a 14-day cooldown for routine version updates. No change to runtime dependencies or merge gates.

## [2.3.0] - 2026-12-21

### Added
- **Systems Engineering Documentation Tree (`docs/`):** Organized engineering, architecture, verification, operations, and governance docs under `docs/`, adding the master index (`docs/README.md`), Architecture Decision Records (`ADR-001`..`ADR-004`), `docs/verification/test-strategy.md`, `docs/verification/traceability-matrix.md`, `docs/operations/installation-and-deployment.md`, `docs/operations/troubleshooting.md`, and `docs/governance/release-process.md`.
- **Native PowerShell Conceptual & Linked Help (`Get-Help`):** Added `en-US/about_PSAwake.help.txt` (bundled in the offline installer and release archive) and `.LINK` cross-references in the installer and build scripts.
- **GitHub Community Health & Templates:** Added `SECURITY.md`, `CONTRIBUTING.md`, `CODE_OF_CONDUCT.md`, `SUPPORT.md`, issue templates (`.github/ISSUE_TEMPLATE/`), and `.github/pull_request_template.md`.

## [2.2.0] - 2026-12-18

### Security
- **CI/CD Hardening (`.github/workflows/ci.yml`, `.github/workflows/release.yml`):** Scoped PR `lint` job to `contents: read` with a non-mutating formatting check (removing auto-commit/push), updated GitHub Actions to `@v7`, pinned `PSScriptAnalyzer` (`1.25.0` in CI / `1.25.0` in release) and `Pester` (`6.3.0`) with `-RequiredVersion` (removing `-SkipPublisherCheck`), and added `environment: release` approval gating to the publish job.

### Fixed
- **Thread-Local Concurrent Runspace Safety (`PSAwake.psm1`):** Replaced the module-global stack with a per-thread `ConcurrentDictionary` (`$script:AwakeStacks`), enforced thread and frame-token ownership in `Exit-AwakeState` (`CrossThreadAwakeExit` / `InvalidAwakeFrameOwnership`), scoped `Module.OnRemove` to the executing thread, and added concurrent non-LIFO runspace Pester tests.
- **Merge-Failure Rollback (`PSAwake.psm1`):** Added best-effort rollback to `PreviousRawState` when re-applying merged external thread execution flags fails before throwing `MergeExecutionStateFailed`.
- **Explicit Timezone `-Until` Date Resolution (`PSAwake.psm1`):** Derived time-only `-Until` calendar dates from `[System.TimeZoneInfo]::ConvertTime($Now, $effectiveTz)` instead of `$Now.Date` to handle cross-date UTC/local boundaries accurately.
- **Transactional Offline Installer (`Build-PSAwakeInstaller.ps1`):** Staged installation into a unique `.staging-*` directory and verified all SHA-256 hashes and `Test-ModuleManifest` before swapping into the final version path (with `.backup-*` rollback on failure).
- **`.com` File Support (`PSAwake.psm1`):** Added `.com` to `Invoke-WithAwake -FilePath` allowed extensions, help, and tab-completion to match documentation.
- **`Get-AwakeStatus -Quiet` Contract (`PSAwake.psm1`):** Aligned `-Quiet` to return `[bool]$isActive` (current session lock only), matching the specification and user guide.

## [2.1.0] - 2026-12-13

### Added
- **Installer `-NoImport` Switch:** Added `-NoImport` to `Install-PSAwake.ps1` to stage module files without importing `PSAwake` or running `Get-AwakeStatus` (ideal for `AllSigned` workflows and silent provisioning).
- **Automated GitHub Release Workflow (`.github/workflows/release.yml`):** Added tag-triggered verification, versioned `.zip` packaging, `SHA256SUMS.txt` generation, and idempotent GitHub Release publishing.
- **Code Coverage & Build Gate Enhancements:** Added `-Coverage`, `-MinCoverage`, `-ShowMissed`, `-FixEncoding`, `-Format`, and `-PassThru` options to `Invoke-Build.ps1`.
- **Timezone, DST, & Culture Test Coverage:** Expanded `PSAwake.Tests.ps1` with cross-timezone, DST spring-forward/fall-back, leap-year, ISO-8601 UTC/offset, and non-US culture test suites.

### Changed
- **Web Install (`irm | iex`) Isolation:** Wrapped `Install-PSAwake.ps1` execution in an isolated scriptblock scope so dot-sourced web installs do not leak internal variables or `$ErrorActionPreference`.

## [2.0.0] - 2026-12-13

### Added
- **Composable Stack-Based Wake Ownership:** `Enter-AwakeState` and `Exit-AwakeState` track nested calls on the same thread, merge stronger outer flags (such as `DisplayRequired`), and restore the exact prior Win32 execution state on exit.
- **Extended Type System (`PSAwake.Types.ps1xml`):** Added computed `ScriptProperty` members (`IsAnyAwake`, `IsIndefinite`, `Elapsed`, `RemainingFormatted`, `PromptBadge`), CLI `AliasProperty` shortcuts (`Active`, `Mode`, `Depth`), and the `Summary` `PropertySet`.
- **Custom Formatting Views (`PSAwake.Format.ps1xml`):** Added default 7-column `TableControl` and 12-field `ListControl` views for `PSAwake.Status`.
- **Safe Operation Labels (`-Name`):** Added `-Name` to `Invoke-WithAwake` so `-WhatIf` and transcripts never echo sensitive inline `ScriptBlock` contents.
- **Offline Installer Compiler (`Build-PSAwakeInstaller.ps1`):** Compiles a zero-dependency, SHA-256-verified `dist\Install-PSAwake.ps1` supporting both Desktop (`5.1`) and Core (`7+`) editions plus idempotent `$PROFILE` prompt badge setup.
- **CI & Local Build Gates:** Added `PSScriptAnalyzerSettings.psd1`, `Invoke-Build.ps1`, and matrix GitHub Actions workflow (`.github/workflows/ci.yml`) testing both PowerShell 7 and Windows PowerShell 5.1.
- **Explicit `[OutputType()]` Metadata:** Declared return type contracts across all public and private functions.

### Changed
- **Breaking (`-Until` Validation):** Changed `Start-Awake -Until` to distinguish time-only strings (which roll forward to tomorrow if past) from full local date/time timestamps (which now throw a terminating error if in the past).
- **Breaking (`-FilePath` Validation):** Restricted `Invoke-WithAwake -FilePath` to literal existing `.ps1`, `.cmd`, `.bat`, and `.exe` files rather than arbitrary command/alias resolution.
- **Information Stream Output:** Replaced `Write-Host` banners with `Write-Information` (`-Tags 'Awake'`) for clean stream `6>` redirection in automated pipelines.
- **Multi-Day Duration Formatting:** Fixed `>24h` modulo wrapping by formatting multi-day countdowns and elapsed runtimes as `Xd hh:mm:ss`.

### Removed
- Removed periodic loop `SetThreadExecutionState` re-assertions inside `Start-Awake` (`ES_CONTINUOUS` persists until explicitly changed).
- Removed direct `$global:LASTEXITCODE` automatic-variable mutation in `Invoke-WithAwake`.

## [1.1.0] - 2026-12-13

### Added
- Added `Get-AwakeStatus` (`awakestatus`, `gawake`) using unprivileged `powrprof.dll` (`CallNtPowerInformation`) queries to inspect OS-wide wake flags alongside session state.
- Added initial Pester 5 unit test suite with isolated Win32 P/Invoke mock seams.

## [1.0.0] - 2026-12-13

### Added
- Initial `PSAwake` module release featuring `Start-Awake` (`awake`), `Invoke-WithAwake` (`iawake`), strongly typed C# `[Flags] uint` `ExecutionState` interop, and argument tab-completers.

[Unreleased]: https://github.com/mamanakis/PS-Tools/compare/v2.7.0...HEAD
[2.7.0]: https://github.com/mamanakis/PS-Tools/compare/v2.6.1...v2.7.0
[2.6.1]: https://github.com/mamanakis/PS-Tools/compare/v2.6.0...v2.6.1
[2.6.0]: https://github.com/mamanakis/PS-Tools/compare/v2.5.9...v2.6.0
[2.5.9]: https://github.com/mamanakis/PS-Tools/compare/v2.5.8...v2.5.9
[2.5.8]: https://github.com/mamanakis/PS-Tools/compare/v2.5.7...v2.5.8
[2.5.7]: https://github.com/mamanakis/PS-Tools/compare/v2.5.6...v2.5.7
[2.5.6]: https://github.com/mamanakis/PS-Tools/compare/v2.5.5...v2.5.6
[2.5.5]: https://github.com/mamanakis/PS-Tools/compare/v2.5.4...v2.5.5
[2.5.4]: https://github.com/mamanakis/PS-Tools/compare/v2.5.3...v2.5.4
[2.5.3]: https://github.com/mamanakis/PS-Tools/compare/v2.5.2...v2.5.3
[2.5.2]: https://github.com/mamanakis/PS-Tools/compare/v2.5.1...v2.5.2
[2.5.1]: https://github.com/mamanakis/PS-Tools/compare/v2.5.0...v2.5.1
[2.5.0]: https://github.com/mamanakis/PS-Tools/compare/v2.4.0...v2.5.0
[2.4.0]: https://github.com/mamanakis/PS-Tools/compare/v2.3.0...v2.4.0
[2.3.0]: https://github.com/mamanakis/PS-Tools/compare/v2.2.0...v2.3.0
[2.2.0]: https://github.com/mamanakis/PS-Tools/compare/v2.1.0...v2.2.0
[2.1.0]: https://github.com/mamanakis/PS-Tools/compare/v2.0.0...v2.1.0
[2.0.0]: https://github.com/mamanakis/PS-Tools/releases/tag/v2.0.0
[1.1.0]: https://github.com/mamanakis/PS-Tools/releases/tag/v1.1.0
[1.0.0]: https://github.com/mamanakis/PS-Tools/releases/tag/v1.0.0
