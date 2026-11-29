function Get-HrStatusRemoteScript {
    [CmdletBinding()]
    param([string]$VpnAdapterPattern)
    $template = @'
try {
    $ErrorActionPreference = 'Stop'
    $r = [ordered]@{ computerName = $env:COMPUTERNAME; batteryPercent = $null; onAcPower = $null; lastBootUtc = $null; uptimeSeconds = $null; vpnAdaptersUp = $null; temperatureCelsius = $null; temperatureDetail = $null }
    Add-Type -AssemblyName System.Windows.Forms
    $p = [System.Windows.Forms.SystemInformation]::PowerStatus
    $line = [string]$p.PowerLineStatus
    if ($line -eq 'Online') { $r.onAcPower = $true } elseif ($line -eq 'Offline') { $r.onAcPower = $false }
    if ($p.BatteryLifePercent -le 1) { $r.batteryPercent = [int][math]::Round($p.BatteryLifePercent * 100) }
    $os = Get-CimInstance -ClassName Win32_OperatingSystem
    $r.lastBootUtc = $os.LastBootUpTime.ToUniversalTime().ToString('o')
    $r.uptimeSeconds = [long]((Get-Date) - $os.LastBootUpTime).TotalSeconds
__VPN_LINE__
    try {
        $zones = @(Get-CimInstance -Namespace 'root/wmi' -ClassName MSAcpi_ThermalZoneTemperature)
        if ($zones.Count -gt 0) { $r.temperatureCelsius = [math]::Round((($zones | Measure-Object -Property CurrentTemperature -Maximum).Maximum / 10) - 273.15, 1) }
        else { $r.temperatureDetail = 'No ACPI thermal zone is exposed.' }
    } catch { $r.temperatureDetail = $_.Exception.Message }
    $r | ConvertTo-Json -Compress
} catch { [Console]::Error.WriteLine($_.Exception.Message); exit 1 }
'@
    # Temperature collection is best-effort because some Windows machines expose no ACPI thermal zone; its failure is reported as data rather than failing the whole status request.
    if ([string]::IsNullOrEmpty($VpnAdapterPattern)) {
        return $template.Replace("`n__VPN_LINE__", '')
    }
    $escapedPattern = $VpnAdapterPattern -replace "'", "''"
    $vpnLine = "    `$r.vpnAdaptersUp = @(Get-NetAdapter | Where-Object { `$_.InterfaceDescription -like '$escapedPattern' -and `$_.Status -eq 'Up' }).Count"
    return $template.Replace("`n__VPN_LINE__", "`n$vpnLine")
}
