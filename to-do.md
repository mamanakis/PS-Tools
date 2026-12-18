Note: After pushing to GitHub, create a release environment under Settings → Environments with required reviewers so release.yml's environment: release gate is enforced.
## to-do
#1 [DONE -> WP-003 / PM-002] deleted `origin/fix/concurrent` and merged `origin/no-display-line-when-not-awake` (`c7abfbf`)
#2 [DONE -> WP-003 / PM-002 / RSK-004 / FND-004] created GitHub `release` environment (`id: 31250424761`) with `v*` tag policy and verified `main` ruleset `29454451` (`ghEvidence.tmp.md`)
#3 [DONE -> IMP-002 / TEST-003] add concurrent-runspace Pester test block (merged in `6841cc4`, verified `64/64` passed, `88.7%` coverage on both PS 5.1 & PS 7)
#4 [IN PROGRESS -> WP-004 / PM-003] bumped `PSAwake.psd1` to `2.2.0` and verified `validate_projectos.py` (`errors=0`) + dual-edition `Invoke-Build.ps1 -Coverage` (`64/64` passed, `88.7%` on PS 5.1 & PS 7); remaining: delete `no-display-line-when-not-awake` & `projectOS/init` and create clean release staging branch without `project/`

## Patches Applies
#1 not included

#2 (.github/workflows/ci.yml, .github/workflows/release.yml): Removed contents: write and auto-commit/push from the PR lint job (replaced with a non-mutating formatting check), pinned GitHub Actions to commit SHAs, pinned PSScriptAnalyzer (1.23.0) and Pester (5.7.1) with -RequiredVersion, removed -SkipPublisherCheck, and added environment: release to the publish job.

#3 (PSAwake.psm1, PSAwake.Tests.ps1): Replaced the module-global $script:AwakeStack with a thread-local ConcurrentDictionary ($script:AwakeStacks + Get-AwakeThreadStack), enforced strict thread and frame-token ownership in Exit-AwakeState (CrossThreadAwakeExit / InvalidAwakeFrameOwnership), scoped Module.OnRemove to the executing thread, and added unit tests.

#4 (PSAwake.psm1, PSAwake.Tests.ps1): Added best-effort rollback to PreviousRawState on merge failure before throwing MergeExecutionStateFailed, with unit test verification.

#5 (PSAwake.psm1, PSAwake.Tests.ps1): Derived time-only -Until calendar dates from [System.TimeZoneInfo]::ConvertTime($Now, $effectiveTz) instead of $Now.Date, and added a cross-date UTC/MST boundary test.

#6 (Build-PSAwakeInstaller.ps1): Made installation transactional using a uniquely named .staging-* directory, validating all SHA-256 hashes and Test-ModuleManifest before swapping into the final version directory (with .backup-* rollback on failure).

#7 (PSAwake.psm1, PSAwake.Tests.ps1): Added .com to $allowedExtensions, comment-based help, and the FilePath argument completer, with a unit test.

#8 (PSAwake.psm1, PSAwake.Tests.ps1): Aligned Get-AwakeStatus -Quiet to return [bool]$isActive (current session active only) to match the specification and docs, with a unit test.


## Audit Comments

### 2. High — CI/CD privilege and dependency supply-chain exposure

The `lint` job grants `contents: write`, checks out the branch associated with a push or same-repository pull request, and can commit/push changes. The workflow also installs PowerShell modules from PSGallery using minimum-version constraints rather than immutable versions. The test and release verification paths mark PSGallery trusted and install Pester with `-SkipPublisherCheck`.

**Impact:** This is a conditional but significant escalation path: if users who should not receive repository write authority can create same-repository pull-request branches, their code is executed in a job holding a write-capable token. Separately, mutable third-party module acquisition expands the build/release supply-chain trust boundary.

**Recommendation:**

- Set `contents: read` for all pull-request validation jobs; do not push formatting commits from PR-triggered workflows.

- Make formatting a local pre-commit action or a non-mutating CI validation step.

- If an automated formatter is required, isolate it behind a protected, reviewed workflow that only acts on trusted branches and restricted paths.

- Pin GitHub Actions to immutable commit SHAs, not version tags.

- Pin Pester and PSScriptAnalyzer to approved exact versions; avoid `-SkipPublisherCheck`.

- Prefer a prebuilt, controlled CI image or verify downloaded module hashes before importing them.

- Protect release tags and require an approval-controlled release environment before granting `contents: write`.

---

### 3. High — Module-global stack is unsafe for concurrent runspaces/threads

`SetThreadExecutionState` is thread-specific, but the implementation stores all wake-lock frames in one `$script:AwakeStack`. The code only merges outer flags when the stack’s top frame belongs to the current managed thread. On cleanup, `Exit-AwakeState` pops only when the current frame is the global stack top; otherwise it restores state but leaves the frame in the stack. The module unload handler can then clear the stack without restoring an originating thread’s lock if unload occurs from a different thread. The design itself describes the stack as supporting “same-thread” nesting, but the implementation does not enforce that boundary.

**Impact:** Concurrent runspaces, parallel pipelines, or other multi-threaded invocation patterns can produce stale `IsSessionActive`/nesting values and potentially fail to restore the intended state on the originating thread.

**Recommendation:**

- Replace the single module-global stack with a thread-local stack, keyed to the executing thread.

- Explicitly reject cross-thread cleanup rather than silently clearing tracking state.

- Keep a frame ownership token and verify ownership before restore/pop.

- Add tests using concurrent runspaces or thread jobs that enter and exit in non-LIFO global order.

---

### 4. Medium — Merge failure can temporarily downgrade an existing wake state

When an external pre-existing state includes stronger flags, `Enter-AwakeState` first applies the requested flags, then makes a second call to reapply the merged state. If that second call fails, the function throws `MergeExecutionStateFailed` but does not attempt a best-effort rollback to `PreviousRawState`.

**Impact:** For example, an existing display-required state could be replaced by a system-only state after the first call and remain downgraded when the merge call fails.

**Recommendation:** On merge failure, attempt to restore the saved raw prior state before throwing the terminating error. Preserve the original merge error, while logging any rollback failure as supplementary diagnostic information.

---

### 5. Medium — Explicit timezone handling can use the wrong date

For time-only `-Until` input, the code constructs the candidate using `$Now.Date`, then applies `$effectiveTz`. If callers supply a `-TimeZone` whose local calendar date differs from `$Now`’s offset/date, this can schedule the target a day early or late.

**Example:** At `2026-12-14T02:00:00Z`, it is still 19:00 on 13 December in U.S. Mountain time. Requesting `17:00` in Mountain time should first evaluate the target timezone’s local date, not UTC’s date.

**Recommendation:** Derive the date with the effective timezone first, conceptually:

```powershell

$targetZoneNow = [System.TimeZoneInfo]::ConvertTime($Now, $effectiveTz)

$localCandidate = $targetZoneNow.Date.Add($timeOfDay)

```

Then apply the existing DST-invalid-time and future-instant checks. The project has substantial timezone/DST tests, but it lacks a test where `$Now.Offset` and the explicitly supplied target timezone fall on different calendar dates.

---

### 6. Medium — Installer is not transactional

The installer creates the final version directory and writes/verifies each file in place. If any write, hash check, or manifest validation fails after earlier writes succeed, the target can contain a partial or inconsistent `PSAwake\\<version>` directory.

**Impact:** A failed installation can leave an auto-discoverable but broken module version on the endpoint.

**Recommendation:**

- Write all files to a uniquely named staging directory.

- Verify every payload hash and run `Test-ModuleManifest` against the staged module.

- Replace or move the staged directory into the final version path only after full validation.

- On failure, remove only the staging directory and retain the previous known-good installation.

The current installer does correctly use `ShouldProcess` and per-file hash verification, so this is a reliability/atomicity gap rather than an absence of integrity checks.

---

### 7. Low — `.com` files are documented but rejected

The requirements, specification, design, and user guide say `Invoke-WithAwake -FilePath` supports `.com` files. The implementation’s `$allowedExtensions` contains only `.ps1`, `.cmd`, `.bat`, and `.exe`.

**Recommendation:** Either add `.com` to `$allowedExtensions` and test it, or remove `.com` from every document/specification. The current condition is a functional/documentation mismatch.

---

### 8. Low — `Get-AwakeStatus -Quiet` contract is inconsistent

The written requirement and operations guide describe `-Quiet` as indicating whether the **current session** has an active lock. The implementation returns true if either the session has a lock **or** the OS-wide query reports a system/display requirement from another process.

**Recommendation:** Choose one contract and align code, comment-based help, tests, requirements, and usage documentation. For scripting clarity, I recommend:

- `-Quiet` = current session active only.

- `.IsAnyAwake` = current session or OS-wide state.

- Add a separate explicit switch if OS-wide Boolean behavior is needed.
