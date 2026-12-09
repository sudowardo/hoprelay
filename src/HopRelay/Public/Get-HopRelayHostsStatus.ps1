<#
.SYNOPSIS
Reads the managed HopRelay domain entries from the Windows hosts file and compares them to config.json.

.DESCRIPTION
Inspects the HopRelay-managed block inside the hosts file without modifying it and reports
whether the configured mapped domains match the currently active hosts entries.

.PARAMETER ConfigPath
Path to the HopRelay client configuration JSON file. Defaults to %APPDATA%\HopRelay\config.json.

.PARAMETER HostsPath
Path to the hosts file. Defaults to %SystemRoot%\System32\drivers\etc\hosts.

.EXAMPLE
Get-HopRelayHostsStatus
#>
function Get-HopRelayHostsStatus {
    [CmdletBinding()]
    param(
        [string]$ConfigPath = (Join-Path $env:APPDATA 'HopRelay\config.json'),
        [string]$HostsPath = (Get-HrDefaultHostsPath)
    )
    $ErrorActionPreference = 'Stop'
    $desired = @()
    if (Test-Path -LiteralPath $ConfigPath -PathType Leaf) {
        $gateways = @(Import-HrConfig -Path $ConfigPath)
        $desired = @(Get-HrDesiredHostEntry -Gateways $gateways)
    }
    $current = @()
    if (Test-Path -LiteralPath $HostsPath -PathType Leaf) {
        $content = [IO.File]::ReadAllText($HostsPath)
        $current = @(Get-HrManagedHostEntry -Content $content)
    }
    $inSync = Test-HrHostEntryMatch -Desired $desired -Current $current
    return [pscustomobject]@{
        HostsPath = $HostsPath
        InSync = $inSync
        Desired = @($desired)
        Current = @($current)
    }
}
