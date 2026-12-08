function Get-HrSshdService {
    [CmdletBinding()] param()
    return Get-Service -Name sshd -ErrorAction SilentlyContinue
}
function Get-HrSshdConfigContent {
    [CmdletBinding()] param()
    $path = Join-Path $env:ProgramData 'ssh\sshd_config'
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { return $null }
    return @([IO.File]::ReadAllLines($path))
}
function Test-HrSshdConfiguredPort {
    [CmdletBinding()] param([Parameter(Mandatory=$true)][int]$SshPort)
    if ($SshPort -eq 22) { return $true }
    $lines = Get-HrSshdConfigContent
    if ($null -eq $lines) { return $false }
    $pattern = "^\s*Port\s+$SshPort(\s|#|$)"
    foreach ($line in @($lines)) {
        if ([string]$line -match $pattern) { return $true }
    }
    return $false
}
function Set-HrSshdStartupType {
    [CmdletBinding()] param([Parameter(Mandatory=$true)][string]$StartupType)
    Set-Service -Name sshd -StartupType $StartupType -ErrorAction Stop
}
function Start-HrSshdService {
    [CmdletBinding()] param()
    Start-Service -Name sshd -ErrorAction Stop
}
function Stop-HrSshdService {
    [CmdletBinding()] param()
    Stop-Service -Name sshd -Force -ErrorAction Stop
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
    $service = Get-HrSshdService
    if ($null -eq $service) { throw "The sshd service does not exist. Install Windows OpenSSH Server before running Install-HopRelayGateway." }
    if ($Context.ContainsKey('SshPort') -and [int]$Context.SshPort -ne 22) {
        if (-not (Test-HrSshdConfiguredPort -SshPort ([int]$Context.SshPort))) {
            Write-Warning "SshPort is set to $($Context.SshPort), but sshd_config does not appear to configure 'Port $($Context.SshPort)'. Ensure sshd is configured to listen on port $($Context.SshPort) and restarted."
        }
    }
    $prior = @{ startType = [string]$service.StartType; status = [string]$service.Status }
    Set-HrSshdStartupType -StartupType Automatic
    if ([string]$service.Status -ne 'Running') { Start-HrSshdService }
    return $prior
}
function Undo-HrSshdStep {
    [CmdletBinding()] param([Parameter(Mandatory=$true)][hashtable]$Prior)
    if ($null -eq (Get-HrSshdService)) {
        Write-Warning 'The sshd service was not found; skipped reverting sshd service state.'
        return
    }
    if ($Prior.ContainsKey('startType') -and -not [string]::IsNullOrEmpty($Prior.startType)) {
        Set-HrSshdStartupType -StartupType $Prior.startType
    }
    if ($Prior.ContainsKey('status') -and $Prior.status -ne 'Running') { Stop-HrSshdService }
}
