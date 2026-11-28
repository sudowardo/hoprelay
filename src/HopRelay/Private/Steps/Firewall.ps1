function Get-HrFirewallRule {
    [CmdletBinding()] param([Parameter(Mandatory=$true)][string]$Name)
    return Get-NetFirewallRule -Name $Name -ErrorAction SilentlyContinue
}
function Get-HrFirewallRulePortFilter {
    [CmdletBinding()] param([Parameter(Mandatory=$true)][psobject]$Rule)
    return $Rule | Get-NetFirewallPortFilter
}
function Get-HrFirewallRuleAddressFilter {
    [CmdletBinding()] param([Parameter(Mandatory=$true)][psobject]$Rule)
    return $Rule | Get-NetFirewallAddressFilter
}
function New-HrFirewallRule {
    [CmdletBinding()] param(
        [Parameter(Mandatory=$true)][string]$Name,
        [Parameter(Mandatory=$true)][int]$LocalPort,
        [Parameter(Mandatory=$true)][string]$RemoteAddress
    )
    New-NetFirewallRule -Name $Name -DisplayName $Name -Direction Inbound -Protocol TCP -LocalPort $LocalPort -RemoteAddress $RemoteAddress -Action Allow -Profile Any -Enabled True | Out-Null
}
function Remove-HrFirewallRule {
    [CmdletBinding()] param([Parameter(Mandatory=$true)][string]$Name)
    Remove-NetFirewallRule -Name $Name
}
function Disable-HrFirewallRule {
    [CmdletBinding()] param([Parameter(Mandatory=$true)][string]$Name)
    Disable-NetFirewallRule -Name $Name
}
function Enable-HrFirewallRule {
    [CmdletBinding()] param([Parameter(Mandatory=$true)][string]$Name)
    Enable-NetFirewallRule -Name $Name
}
function Test-HrFirewallStep {
    [CmdletBinding()] param([Parameter(Mandatory=$true)][hashtable]$Context)
    $rule = Get-HrFirewallRule -Name 'HopRelay-SSH-In'
    if ($null -eq $rule -or [string]$rule.Enabled -ne 'True') { return $false }
    $portFilter = Get-HrFirewallRulePortFilter -Rule $rule
    $addressFilter = Get-HrFirewallRuleAddressFilter -Rule $rule
    $localPorts = @($portFilter.LocalPort)
    $remoteAddresses = @($addressFilter.RemoteAddress)
    if ($localPorts.Count -ne 1 -or [string]$localPorts[0] -ne [string]$Context.SshPort) { return $false }
    if ($remoteAddresses.Count -ne 1 -or [string]$remoteAddresses[0] -ne [string]$Context.AllowedClientAddress) { return $false }
    $builtIn = Get-HrFirewallRule -Name 'OpenSSH-Server-In-TCP'
    if ($null -ne $builtIn -and [string]$builtIn.Enabled -eq 'True') { return $false }
    return $true
}
function Set-HrFirewallStep {
    [CmdletBinding()] param([Parameter(Mandatory=$true)][hashtable]$Context)
    $builtIn = Get-HrFirewallRule -Name 'OpenSSH-Server-In-TCP'
    $prior = @{ builtInWasEnabled = $false }
    if ($null -ne $builtIn -and [string]$builtIn.Enabled -eq 'True') {
        $prior.builtInWasEnabled = $true
        Disable-HrFirewallRule -Name 'OpenSSH-Server-In-TCP'
    }
    if ($null -ne (Get-HrFirewallRule -Name 'HopRelay-SSH-In')) { Remove-HrFirewallRule -Name 'HopRelay-SSH-In' }
    New-HrFirewallRule -Name 'HopRelay-SSH-In' -LocalPort $Context.SshPort -RemoteAddress $Context.AllowedClientAddress
    return $prior
}
function Undo-HrFirewallStep {
    [CmdletBinding()] param([Parameter(Mandatory=$true)][hashtable]$Prior)
    Remove-HrFirewallRule -Name 'HopRelay-SSH-In'
    if ($Prior.ContainsKey('builtInWasEnabled') -and $Prior.builtInWasEnabled) {
        Enable-HrFirewallRule -Name 'OpenSSH-Server-In-TCP'
    }
}
