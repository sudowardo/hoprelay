@{
    RootModule = 'HopRelay.psm1'
    ModuleVersion = '0.1.0'
    GUID = '5a9a03f8-0459-4708-b4e8-26752d38ae59'
    Author = 'Alex Ramos'
    CompanyName = 'HopRelay'
    Copyright = '(c) 2026 Alex Ramos. MIT License.'
    Description = 'Orchestrates a Windows machine as an SSH jump host gateway.'
    PowerShellVersion = '5.1'
    FormatsToProcess = @('HopRelay.Format.ps1xml')
    FunctionsToExport = @('Install-HopRelayGateway','Initialize-HopRelayConfig','Uninstall-HopRelayGateway','Export-HopRelaySshConfig','Test-HopRelay','Get-HopRelayGatewayStatus','New-HopRelayGatewayBundle','Invoke-HopRelayBundle','Reset-HopRelayClient','Invoke-HopRelayBridgeRequest','Stop-HopRelayGateway','Get-HopRelayHostsStatus','Sync-HopRelayHostsFile','Clear-HopRelayHostsFile')
    CmdletsToExport = @()
    VariablesToExport = @()
    AliasesToExport = @()
}
