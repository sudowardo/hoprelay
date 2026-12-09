$privateFiles = Get-ChildItem -Path (Join-Path $PSScriptRoot 'Private') -Filter '*.ps1' -Recurse -File | Sort-Object FullName
foreach ($file in $privateFiles) { . $file.FullName }
$publicFiles = Get-ChildItem -Path (Join-Path $PSScriptRoot 'Public') -Filter '*.ps1' -File | Sort-Object Name
foreach ($file in $publicFiles) { . $file.FullName }
Export-ModuleMember -Function @(
    'Install-HopRelayGateway',
    'Initialize-HopRelayConfig',
    'Uninstall-HopRelayGateway',
    'Export-HopRelaySshConfig',
    'Test-HopRelay',
    'Get-HopRelayGatewayStatus',
    'New-HopRelayGatewayBundle',
    'Invoke-HopRelayBundle',
    'Reset-HopRelayClient',
    'Invoke-HopRelayBridgeRequest',
    'Stop-HopRelayGateway',
    'Get-HopRelayHostsStatus',
    'Sync-HopRelayHostsFile',
    'Clear-HopRelayHostsFile'
)
