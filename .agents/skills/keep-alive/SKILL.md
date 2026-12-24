# Skill: Long-Running Keep-Alive (via PSAwake)

This skill enables an AI agent to protect long-running background tasks, integration tests, or compilation loops from being interrupted by Windows idle-sleep or screen timeouts on the developer's host machine.

## 💡 Description
This skill leverages the repository's native `PSAwake` keep-alive engine to temporarily acquire a Win32 thread-local wake lock for the duration of an executed scriptblock or process command.

## 🎯 When to Use
- When you are commanded to run heavy tasks (e.g., `.\Invoke-Build.ps1 -Coverage`) that will take more than 2-3 minutes to execute.
- When an approved background task must not be interrupted by Windows idle sleep. PSAwake does not prevent lock or logoff policies.

## ⚙️ How to Activate and Execute

### Step 1: Import the Local Module
Before running the intensive workload, locate the directory and import the module manifest:
```powershell
Import-Module .\PSAwake.psd1 -Force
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

## 🛡 Fault Tolerance & Safety
- **Cancellation:** If `Ctrl+C` unwinds the call, cleanup attempts to restore the prior Win32 state on the owning thread and retries once if Windows reports failure.
- **Pending restoration:** If both attempts fail, `RestoreExecutionStateFailed` is reported. On the owning thread, `Get-AwakeStatus` can show `Restore pending`; the next wake acquisition on that thread tries to recover first. If the request persists, close the PowerShell host.
- **Workload errors:** The original terminating workload error is not masked by a cleanup failure.
