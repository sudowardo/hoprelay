function Get-HrFirewallRule {
    [CmdletBinding()] param([Parameter(Mandatory=$true)][string]$Name)
    return Get-NetFirewallRule -Name $Name -ErrorAction SilentlyContinue
}
function Get-HrFirewallRulePortFilter {
    [CmdletBinding()] param([Parameter(Mandatory=$true)][psobject]$Rule)
    return $Rule | Get-NetFirewallPortFilter -ErrorAction Stop
}
function Get-HrFirewallRuleAddressFilter {
    [CmdletBinding()] param([Parameter(Mandatory=$true)][psobject]$Rule)
    return $Rule | Get-NetFirewallAddressFilter -ErrorAction Stop
}
function New-HrFirewallRule {
    [CmdletBinding()] param(
        [Parameter(Mandatory=$true)][string]$Name,
        [Parameter(Mandatory=$true)][int]$LocalPort,
        [Parameter(Mandatory=$true)][string]$RemoteAddress
    )
    New-NetFirewallRule -Name $Name -DisplayName $Name -Direction Inbound -Protocol TCP -LocalPort $LocalPort -RemoteAddress $RemoteAddress -Action Allow -Profile Any -Enabled True -ErrorAction Stop | Out-Null
}
function Remove-HrFirewallRule {
    [CmdletBinding()] param([Parameter(Mandatory=$true)][string]$Name)
    Remove-NetFirewallRule -Name $Name -ErrorAction Stop
}
function Disable-HrFirewallRule {
    [CmdletBinding()] param([Parameter(Mandatory=$true)][string]$Name)
    Disable-NetFirewallRule -Name $Name -ErrorAction Stop
}
function Enable-HrFirewallRule {
    [CmdletBinding()] param([Parameter(Mandatory=$true)][string]$Name)
    Enable-NetFirewallRule -Name $Name -ErrorAction Stop
}
function Test-HrFirewallStep {
    [CmdletBinding()] param([Parameter(Mandatory=$true)][hashtable]$Context)
    $rule = Get-HrFirewallRule -Name 'HopRelay-SSH-In'
    if ($null -eq $rule -or [string]$rule.Enabled -ne 'True') { return $false }
    if ([string]$rule.Direction -ne 'Inbound' -or [string]$rule.Action -ne 'Allow' -or [string]$rule.Profile -ne 'Any') { return $false }
    $portFilter = Get-HrFirewallRulePortFilter -Rule $rule
    if ([string]$portFilter.Protocol -ne 'TCP') { return $false }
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
    if ($null -ne (Get-HrFirewallRule -Name 'HopRelay-SSH-In')) {
        Remove-HrFirewallRule -Name 'HopRelay-SSH-In'
    }
    if ($Prior.ContainsKey('builtInWasEnabled') -and $Prior.builtInWasEnabled) {
        if ($null -ne (Get-HrFirewallRule -Name 'OpenSSH-Server-In-TCP')) {
            Enable-HrFirewallRule -Name 'OpenSSH-Server-In-TCP'
        }
        else {
            Write-Warning "Built-in firewall rule 'OpenSSH-Server-In-TCP' was not found; skipped re-enabling it."
        }
    }
}
