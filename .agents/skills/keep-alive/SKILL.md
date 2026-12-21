# Skill: Long-Running Keep-Alive (via PSAwake)

This skill enables an AI agent to protect long-running background tasks, integration tests, or compilation loops from being interrupted by Windows idle-sleep or screen timeouts on the developer's host machine.

## 💡 Description
This skill leverages the repository's native `PSAwake` keep-alive engine to temporarily acquire a Win32 thread-local wake lock for the duration of an executed scriptblock or process command.

## 🎯 When to Use
- When you are commanded to run heavy tasks (e.g., `.\Invoke-Build.ps1 -Coverage` or complex Terraform deployments) that will take more than 2-3 minutes to execute.
- When running unattended automation on a Windows workstation where domain Group Policies (GPOs) might forcefully log off or sleep inactive sessions.

## ⚙️ How to Activate and Execute

### Step 1: Import the Local Module
Before running the intensive workload, locate the directory and import the module manifest:
```powershell
Import-Module .\PSAwake.psd1 -Force
```

### Step 2: Wrap the Workload in a Wake Lock
Use `Invoke-WithAwake` (or its alias `iawake`) to execute the long-running process safely. This merges execution flags and guarantees a clean state restore even on error or terminal cancellation.

#### Example A: Wrapping a Local Build/Test Script
```powershell
iawake -Name "Full Verification Suite" -DisplayOn {
    .\Invoke-Build.ps1 -FixEncoding -Format -Coverage -Verbosity Normal
}
```

#### Example B: Running a CLI Tool With Arguments
```powershell
iawake -Name "Database Migration" -DisplayOn {
    npm run migrate -- --force
}
```

#### Example C: Keeping Awake until a Specific Hour (e.g., end of workday)
If you want to keep the current session open for interactive tasks:
```powershell
Start-Awake -Until '17:00' -DisplayOn
```

## 🛡 Fault Tolerance & Safety
- **Ctrl+C Handling:** If you or the parent process interrupts execution, the underlying `finally` block in the stack automatically restores the previous Win32 sleep state.
- **Error Preservation:** If the nested script block fails, the wake lock is released immediately, and the original workload exception is propagated without being masked.
