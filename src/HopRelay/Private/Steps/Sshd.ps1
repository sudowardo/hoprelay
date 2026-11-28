function Get-HrSshdService {
    [CmdletBinding()] param()
    return Get-Service -Name sshd -ErrorAction SilentlyContinue
}
function Set-HrSshdStartupType {
    [CmdletBinding()] param([Parameter(Mandatory=$true)][string]$StartupType)
    Set-Service -Name sshd -StartupType $StartupType
}
function Start-HrSshdService {
    [CmdletBinding()] param()
    Start-Service -Name sshd
}
function Stop-HrSshdService {
    [CmdletBinding()] param()
    Stop-Service -Name sshd -Force
}
function Test-HrSshdStep {
    [CmdletBinding()] param([Parameter(Mandatory=$true)][hashtable]$Context)
    [void]$Context
    $service = Get-HrSshdService
    if ($null -eq $service) { throw "The sshd service does not exist. Install Windows OpenSSH Server before running Install-HopRelayGateway." }
    return ([string]$service.StartType -eq 'Automatic' -and [string]$service.Status -eq 'Running')
}
function Set-HrSshdStep {
    [CmdletBinding()] param([Parameter(Mandatory=$true)][hashtable]$Context)
    [void]$Context
    $service = Get-HrSshdService
    if ($null -eq $service) { throw "The sshd service does not exist. Install Windows OpenSSH Server before running Install-HopRelayGateway." }
    $prior = @{ startType = [string]$service.StartType; status = [string]$service.Status }
    Set-HrSshdStartupType -StartupType Automatic
    if ([string]$service.Status -ne 'Running') { Start-HrSshdService }
    return $prior
}
function Undo-HrSshdStep {
    [CmdletBinding()] param([Parameter(Mandatory=$true)][hashtable]$Prior)
    if ($Prior.ContainsKey('startType') -and -not [string]::IsNullOrEmpty($Prior.startType)) {
        Set-HrSshdStartupType -StartupType $Prior.startType
    }
    if ($Prior.ContainsKey('status') -and $Prior.status -ne 'Running') { Stop-HrSshdService }
}
