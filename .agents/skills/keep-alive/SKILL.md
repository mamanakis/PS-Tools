---
name: keep-alive
description: Use PSAwake to prevent Windows idle sleep during a long-running, approved task. Use for builds, tests, or other workloads that must stay awake until completion; not to bypass lock or logoff policies.
---

# Skill: Long-Running Keep-Alive (via PSAwake)

This skill enables an AI agent to protect long-running background tasks, integration tests, or compilation loops from being interrupted by Windows idle-sleep or screen timeouts on the developer's host machine.

## 💡 Description
This skill leverages the repository's native `PSAwake` keep-alive engine to temporarily acquire a Win32 thread-local wake lock for the duration of an executed scriptblock or process command.

## 🎯 When to Use
- When you are commanded to run heavy tasks (e.g., `.\Invoke-Build.ps1 -Coverage`) that will take more than 2-3 minutes to execute.
- When an approved background task must not be interrupted by Windows idle sleep. PSAwake does not prevent lock or logoff policies.

## ⚙️ How to Activate and Execute

### Step 1: Import the Module
If PSAwake is not already loaded, use one of the imports below. Do not reload
PSAwake while it owns a wake request. To switch versions, use a fresh session.

```powershell
# Installed module (from any workspace)
Import-Module PSAwake -ErrorAction Stop

# Or, from a trusted PSAwake source checkout
Import-Module .\PSAwake.psd1 -ErrorAction Stop
```

### Step 2: Wrap the Workload in a Wake Lock
Use `Invoke-WithAwake` (or its alias `iawake`) to wrap the workload. It merges execution flags and attempts to restore the prior state when the workload completes or the call unwinds.

#### Example A: Wrapping a Local Build/Test Script
```powershell
iawake -Name "Full Verification Suite" -DisplayOn {
    .\Invoke-Build.ps1 -FixEncoding -Format -Coverage -Verbosity Normal
}
```

#### Example B: Reading a Workspace Directory
```powershell
iawake -Name "Workspace Inventory" {
    Get-ChildItem -LiteralPath . -File
}
```

#### Example C: Keeping Awake until a Specific Hour (e.g., end of workday)
If you want to keep the current session open for interactive tasks:
```powershell
Start-Awake -Until '17:00' -DisplayOn
```

#### Example D: Tracking a Windows shortcut from the local PC
Use this only for an approved launch. The request follows the selected process, not the remote connection. Keep the default `-PickerMode Never` in unattended automation. On PSAwake v2.7.0 or later, opt in to tracking a uniquely matched existing client:

```powershell
iawake -LaunchTarget '.\Cloud PC.lnk' -ProcessNameRegex '^msrdc$' -ReuseExistingProcess
```

Add `-Background` to detach after acquisition. List detached requests with `Get-AwakeStatus -Requests` and release one with `Stop-Awake -Id <request-id>` without closing the client.

## 🛡 Fault Tolerance & Safety
- **Cancellation:** If `Ctrl+C` unwinds the call, cleanup attempts to restore the prior Win32 state on the owning thread and retries once if Windows reports failure.
- **Pending restoration:** If both attempts fail, `RestoreExecutionStateFailed` is reported. On the owning thread, `Get-AwakeStatus` can show `Restore pending`; the next wake acquisition on that thread tries to recover first. If the request persists, close the PowerShell host.
- **Workload errors:** The original terminating workload error is not masked by a cleanup failure.
