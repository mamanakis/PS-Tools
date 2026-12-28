@{
    # Script module file associated with this manifest
    RootModule           = 'PSAwake.psm1'

    # Version number of this module
    ModuleVersion        = '2.7.0'

    # Supported PSEditions (Windows PowerShell 5.1 Desktop & PowerShell 7+ Core)
    CompatiblePSEditions = @('Desktop', 'Core')

    # Unique identifier for this module
    GUID                 = 'a4f8c9e2-7b31-4d9a-9c15-8e2f6b4019d3'

    # Author of this module
    Author               = 'Michael Mamanakis'

    # Description of the functionality provided by this module
    Description          = 'Composable pure-PowerShell Win32 utility to prevent idle Windows sleep and display timeout.'

    # Minimum version of the PowerShell engine required by this module
    PowerShellVersion    = '5.1'

    # Type files (.ps1xml) to be loaded when importing this module
    TypesToProcess       = @(
        'PSAwake.Types.ps1xml'
    )

    # Format files (.ps1xml) to be loaded when importing this module
    FormatsToProcess     = @(
        'PSAwake.Format.ps1xml'
    )


    # Runtime payload shared by the offline installer and the release ZIP.
    FileList             = @(
        'PSAwake.psd1'
        'PSAwake.Types.ps1xml'
        'PSAwake.Format.ps1xml'
        'PSAwake.psm1'
        'PSAwake.Worker.ps1'
        'en-US/about_PSAwake.help.txt'
    )

    # Functions to export from this module (explicit list for fast auto-discovery)
    FunctionsToExport    = @(
        'Start-Awake',
        'Invoke-WithAwake',
        'Get-AwakeStatus',
        'Stop-Awake',
        'Export-AwakeAgentSkills'
    )

    # Cmdlets to export from this module
    CmdletsToExport      = @()

    # Variables to export from this module
    VariablesToExport    = @()

    # Aliases to export from this module
    AliasesToExport      = @(
        'awake',
        'iawake',
        'awakestatus',
        'gawake'
    )

    # Private data to pass to the module specified in RootModule
    PrivateData          = @{
        PSData = @{
            Tags         = @(
                'Windows',
                'PowerShell',
                'Awake',
                'KeepAlive',
                'Caffeinate',
                'PowerToys',
                'PowerManagement',
                'Sleep',
                'Idle',
                'Display',
                'Win32',
                'PSEdition_Desktop',
                'PSEdition_Core'
            )
            LicenseUri   = 'https://github.com/mamanakis/PS-Tools/blob/main/LICENSE'
            ProjectUri   = 'https://github.com/mamanakis/PS-Tools'
            ReleaseNotes = 'v2.7.0: Add detached wake requests, request status and cancellation, shared-client tracking, and foreground process reporting.'
        }
    }
}
