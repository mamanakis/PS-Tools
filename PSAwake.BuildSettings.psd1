@{
    AnalyzerVersion = '1.25.0'
    PesterVersion   = '6.3.0'
    MinCoverage     = 85
    Targets         = @(
        'PSAwake.psm1'
        'PSAwake.Worker.ps1'
        'PSAwake.psd1'
        'PSAwake.ps1'
        'Export-AwakeAgentSkills.ps1'
        'tests/powershell/PSAwake.Runtime.Tests.ps1'
        'tests/powershell/PSAwake.Status.Tests.ps1'
        'tests/powershell/PSAwake.Background.Tests.ps1'
        'tests/powershell/PSAwake.Tooling.Tests.ps1'
        'tests/powershell/PSAwake.TestSetup.ps1'
        'PSScriptAnalyzerSettings.psd1'
        'PSAwake.BuildSettings.psd1'
        'Build-PSAwakeInstaller.ps1'
        'Install-PSAwakeVerified.ps1'
        'Invoke-Build.ps1'
        'tools/Test-PSAwakeStagedFormatting.ps1'
        'tools/Test-PSAwakeInstallerAcceptance.ps1'
        'tools/Invoke-PSAwakeWorkflow.ps1'
        'tools/Invoke-PSAwakeWorkflowGuide.ps1'
        'tests/acceptance/PSAwake.Installer.Tests.ps1'
    )
    TestTargets     = @(
        'tests/powershell/PSAwake.Runtime.Tests.ps1'
        'tests/powershell/PSAwake.Status.Tests.ps1'
        'tests/powershell/PSAwake.Background.Tests.ps1'
        'tests/powershell/PSAwake.Tooling.Tests.ps1'
    )
    CoverageTargets = @(
        'PSAwake.psm1'
        'Build-PSAwakeInstaller.ps1'
        'Invoke-Build.ps1'
    )
}
