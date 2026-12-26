@{
    RootModule        = 'PatchFireDrill.psm1'
    ModuleVersion     = '0.2.0'
    GUID              = '5d0c1f0e-7b1a-4c39-9a52-3f6f0c8e21d4'
    Author            = 'Crying1441'
    Copyright         = '(c) 2026 Crying1441. MIT License.'
    Description       = 'Measures how long a fix takes to become active on a Windows PC, not just installed.'
    PowerShellVersion = '5.1'
    FunctionsToExport = @(
        'Install-PatchFireDrillApp', 'Start-PatchFireDrillApp', 'Stop-PatchFireDrillApp', 'Restart-PatchFireDrillApp',
        'Get-PatchFireDrillStatus', 'Start-PatchFireDrill', 'Add-PatchFireDrillEvent', 'Update-PatchFireDrill',
        'Get-PatchFireDrill', 'Export-PatchFireDrillResult', 'Watch-PatchFireDrill',
        'New-PatchFireDrillReport', 'Remove-PatchFireDrill'
    )
    CmdletsToExport   = @()
    VariablesToExport = @()
    AliasesToExport   = @()
}
