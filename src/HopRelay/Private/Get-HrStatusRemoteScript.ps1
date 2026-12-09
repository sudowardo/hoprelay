function Get-HrStatusRemoteScript {
    [CmdletBinding()]
    param(
        [string]$VpnAdapterPattern,
        [AllowNull()][object[]]$Targets,
        # Must stay equal to the rule name the Firewall step creates (Private/Steps/Firewall.ps1).
        [string]$FirewallRuleName = 'HopRelay-SSH-In',
        # Quick mode skips the expensive detail readings; their keys stay null in the same JSON shape.
        [switch]$Quick
    )
    # The template runs on the gateway under Windows PowerShell 5.1, so it avoids every newer language feature.
    $template = @'
try {
    $ErrorActionPreference = 'Stop'
    # Progress records would otherwise be serialized as CLIXML onto stderr and bury a real error message.
    $global:ProgressPreference = 'SilentlyContinue'
    $r = [ordered]@{ computerName = $env:COMPUTERNAME; batteryPercent = $null; onAcPower = $null; lastBootUtc = $null; uptimeSeconds = $null; vpnAdaptersUp = $null; temperatureCelsius = $null; temperatureDetail = $null; pendingRestart = $null; sleepOnAcSeconds = $null; lidActionOnAc = $null; networkKind = $null; wifiSignalPercent = $null; cpuPercent = $null; memoryTotalBytes = $null; memoryUsedBytes = $null; diskTotalBytes = $null; diskFreeBytes = $null; batteryMinutesRemaining = $null; batteryHealthPercent = $null; sshdRunning = $null; sshdAutomatic = $null; firewallAllowedAddress = $null; services = @() }
    # Every reading is best-effort: a single unreadable reading stays null and must not fail the whole status, so its catch is intentionally empty.
    # $p, $line and $os are reused further down and stay null when their source could not be read.
    $p = $null
    $line = $null
    $os = $null
    try {
        Add-Type -AssemblyName System.Windows.Forms
        $p = [System.Windows.Forms.SystemInformation]::PowerStatus
        $line = [string]$p.PowerLineStatus
    } catch { }
    try {
        if ($line -eq 'Online') { $r.onAcPower = $true } elseif ($line -eq 'Offline') { $r.onAcPower = $false }
    } catch { }
    try {
        if ($null -ne $p -and $p.BatteryLifePercent -le 1) { $r.batteryPercent = [int][math]::Round($p.BatteryLifePercent * 100) }
    } catch { }
#__HR_FULL_BEGIN__
    try { $os = Get-CimInstance -ClassName Win32_OperatingSystem } catch { }
    try {
        if ($null -ne $os) {
            $r.lastBootUtc = $os.LastBootUpTime.ToUniversalTime().ToString('o')
            $r.uptimeSeconds = [long]((Get-Date) - $os.LastBootUpTime).TotalSeconds
        }
    } catch { }
#__HR_FULL_END__
__VPN_LINE__
#__HR_FULL_BEGIN__
    try {
        $zones = @(Get-CimInstance -Namespace 'root/wmi' -ClassName MSAcpi_ThermalZoneTemperature)
        if ($zones.Count -gt 0) { $r.temperatureCelsius = [math]::Round((($zones | Measure-Object -Property CurrentTemperature -Maximum).Maximum / 10) - 273.15, 1) }
        else { $r.temperatureDetail = 'No ACPI thermal zone is exposed.' }
    } catch { $r.temperatureDetail = $_.Exception.Message }
#__HR_FULL_END__

    try {
        $r.pendingRestart = ((Test-Path -LiteralPath 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\RebootRequired') -or (Test-Path -LiteralPath 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending'))
    } catch { }

#__HR_FULL_BEGIN__
    function Get-AcValue {
        param([string]$SubGroup, [string]$Setting)
        $output = @(& powercfg.exe /query SCHEME_CURRENT $SubGroup $Setting 2>&1 | ForEach-Object { [string]$_ })
        if ($LASTEXITCODE -ne 0) { return $null }
        $hex = @([regex]::Matches(($output -join "`n"), '0x[0-9a-fA-F]{8}') | ForEach-Object { $_.Value })
        # The final two hex indexes are AC then DC; fewer than two means the setting is not exposed.
        if ($hex.Count -lt 2) { return $null }
        return [long][Convert]::ToUInt32($hex[$hex.Count - 2], 16)
    }
    try { $r.sleepOnAcSeconds = Get-AcValue -SubGroup 'SUB_SLEEP' -Setting 'STANDBYIDLE' } catch { }
    try { $r.lidActionOnAc = Get-AcValue -SubGroup 'SUB_BUTTONS' -Setting 'LIDACTION' } catch { }

    try {
        $up = @(Get-NetAdapter -Physical -ErrorAction Stop | Where-Object { $_.Status -eq 'Up' })
        if ($up.Count -gt 0) {
            $wifi = @($up | Where-Object { ([string]$_.NdisPhysicalMedium -eq '9') -or ([string]$_.PhysicalMediaType -match '802\.11') })
            $wifiIndexes = @($wifi | ForEach-Object { [int]$_.ifIndex })
            $upIndexes = @($up | ForEach-Object { [int]$_.ifIndex })
            $kind = $null
            try {
                $routes = @(Get-NetRoute -DestinationPrefix '0.0.0.0/0' -ErrorAction Stop | Sort-Object -Property @{ Expression = { [long]$_.RouteMetric + [long]$_.InterfaceMetric } })
                # A VPN can own the best default route on a virtual adapter, so take the best route that sits on a physical one.
                foreach ($route in $routes) {
                    $index = [int]$route.ifIndex
                    if ($upIndexes -contains $index) {
                        if ($wifiIndexes -contains $index) { $kind = 'Wi-Fi' } else { $kind = 'Ethernet' }
                        break
                    }
                }
            } catch { }
            if ($null -eq $kind) { if ($wifi.Count -gt 0) { $kind = 'Wi-Fi' } else { $kind = 'Ethernet' } }
            $r.networkKind = $kind
        }
    } catch { }
    if ($r.networkKind -eq 'Wi-Fi') {
        try {
            # netsh output is localized; the signal is the only line that ends in a percentage.
            foreach ($wlanLine in @(& netsh.exe wlan show interfaces 2>&1 | ForEach-Object { [string]$_ })) {
                if ($wlanLine -match ':\s*(\d{1,3})%\s*$') {
                    $signal = [int]$Matches[1]
                    if ($signal -le 100) { $r.wifiSignalPercent = $signal }
                    break
                }
            }
        } catch { }
    }

    try {
        # The Win32_Processor load reading is sampled while this script is itself busy; the script is idle during the sleep, so this reads the load of everything else.
        $c1 = Get-CimInstance -ClassName Win32_PerfRawData_PerfOS_Processor -Filter "Name='_Total'"
        Start-Sleep -Milliseconds 1000
        $c2 = Get-CimInstance -ClassName Win32_PerfRawData_PerfOS_Processor -Filter "Name='_Total'"
        $dt = [double]$c2.Timestamp_Sys100NS - [double]$c1.Timestamp_Sys100NS
        # PercentProcessorTime in the raw class is an inverse 100 ns idle counter.
        if ($dt -gt 0) { $busy = (1 - (([double]$c2.PercentProcessorTime - [double]$c1.PercentProcessorTime) / $dt)) * 100; $r.cpuPercent = [int][math]::Max(0, [math]::Min(100, [math]::Round($busy))) }
    } catch { }
    try {
        if ($null -ne $os) {
            $totalBytes = [long]$os.TotalVisibleMemorySize * 1024
            $freeBytes = [long]$os.FreePhysicalMemory * 1024
            if ($totalBytes -gt 0) { $r.memoryTotalBytes = $totalBytes; $r.memoryUsedBytes = $totalBytes - $freeBytes }
        }
    } catch { }
    try {
        $disk = Get-CimInstance -ClassName Win32_LogicalDisk -Filter ("DeviceID='" + $env:SystemDrive + "'")
        if ($null -ne $disk -and $null -ne $disk.Size) { $r.diskTotalBytes = [long]$disk.Size; $r.diskFreeBytes = [long]$disk.FreeSpace }
    } catch { }
#__HR_FULL_END__

    try {
        # BatteryLifeRemaining is in seconds and -1 while Windows has no estimate; it is meaningless on AC.
        if ($null -ne $p -and $line -eq 'Offline' -and $p.BatteryLifeRemaining -ge 0) { $r.batteryMinutesRemaining = [int][math]::Floor($p.BatteryLifeRemaining / 60) }
    } catch { }
#__HR_FULL_BEGIN__
    try {
        $full = (@(Get-CimInstance -Namespace 'root/wmi' -ClassName BatteryFullChargedCapacity) | Measure-Object -Property FullChargedCapacity -Sum).Sum
        $design = (@(Get-CimInstance -Namespace 'root/wmi' -ClassName BatteryStaticData) | Measure-Object -Property DesignedCapacity -Sum).Sum
        if ($full -gt 0 -and $design -gt 0) { $r.batteryHealthPercent = [int][math]::Min(100, [math]::Round($full * 100 / $design)) }
    } catch { }

    try {
        $sshd = Get-Service -Name 'sshd'
        $r.sshdRunning = ([string]$sshd.Status -eq 'Running')
        $r.sshdAutomatic = ([string]$sshd.StartType -eq 'Automatic')
    } catch { }
    try {
        $addresses = @((Get-NetFirewallRule -Name __FIREWALL_RULE__ -ErrorAction Stop | Get-NetFirewallAddressFilter).RemoteAddress | Where-Object { $null -ne $_ } | ForEach-Object { [string]$_ })
        if ($addresses.Count -gt 0) { $r.firewallAllowedAddress = ($addresses -join ',') }
    } catch { }
#__HR_FULL_END__

    $targets = @(__TARGETS__)
    # All connects start before any is awaited so unreachable targets share one 1500 ms wait instead of adding up.
    $probes = @()
    foreach ($target in $targets) {
        $client = New-Object System.Net.Sockets.TcpClient
        $async = $null
        try { $async = $client.BeginConnect($target.host, $target.port, $null, $null) } catch { }
        $probes += @{ name = $target.name; client = $client; async = $async }
    }
    $deadline = [DateTime]::UtcNow.AddMilliseconds(1500)
    $services = @()
    foreach ($probe in $probes) {
        $reachable = $false
        try {
            if ($null -ne $probe.async) {
                $remaining = [int][math]::Max(0, ($deadline - [DateTime]::UtcNow).TotalMilliseconds)
                if ($probe.async.AsyncWaitHandle.WaitOne($remaining, $false)) { $probe.client.EndConnect($probe.async); $reachable = $true }
            }
        } catch { $reachable = $false }
        finally {
            if ($null -ne $probe.async) { try { $probe.async.AsyncWaitHandle.Close() } catch { } }
            $probe.client.Close()
        }
        $services += [ordered]@{ name = $probe.name; reachable = $reachable }
    }
    # Assigned as a property value (never piped on its own) so Windows PowerShell 5.1 keeps a one-element list as a JSON array.
    $r.services = $services
    ConvertTo-Json -InputObject $r -Depth 4 -Compress
} catch { [Console]::Error.WriteLine($_.Exception.Message); exit 1 }
'@
    # Temperature collection is best-effort because some Windows machines expose no ACPI thermal zone; its failure is reported as data rather than failing the whole status request.
    $quote = { param([string]$Text) "'" + ($Text -replace "'", "''") + "'" }
    $vpnLine = ''
    if (-not [string]::IsNullOrEmpty($VpnAdapterPattern)) {
        $vpnLine = "    try { `$r.vpnAdaptersUp = @([System.Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces() | Where-Object { `$_.OperationalStatus -eq 'Up' -and `$_.NetworkInterfaceType -ne 'Loopback' -and `$_.Description -like $(& $quote $VpnAdapterPattern) }).Count } catch { }"
    }
    $targetLiterals = @(foreach ($target in @($Targets)) {
        if ($null -eq $target) { continue }
        $probeHost = [string]$target.host
        $probePort = [int]$target.port
        if ((@($target.PSObject.Properties.Name) -contains 'viaBastion') -and $null -ne $target.viaBastion) {
            $probeHost = [string]$target.viaBastion.host
            $probePort = if ($null -ne $target.viaBastion.port) { [int]$target.viaBastion.port } else { 22 }
        }
        "@{ name = $(& $quote ([string]$target.name)); host = $(& $quote $probeHost); port = $probePort }"
    })
    $replacements = @{
        VPN_LINE = $vpnLine
        TARGETS = ($targetLiterals -join ', ')
        FIREWALL_RULE = (& $quote $FirewallRuleName)
    }
    # One pass over the template, so text that came from the config can never be mistaken for a placeholder.
    $evaluator = [System.Text.RegularExpressions.MatchEvaluator]{ param($match) $replacements[$match.Groups[1].Value] }
    $script = [regex]::Replace($template, '__(VPN_LINE|TARGETS|FIREWALL_RULE)__', $evaluator)
    if ($Quick) {
        # Quick mode is the same template with the full-only sections cut out, so both modes emit the same ordered key set with the skipped readings null.
        $script = [regex]::Replace($script, '(?s)#__HR_FULL_BEGIN__.*?#__HR_FULL_END__', '')
    }
    # The section markers are build machinery and must not reach the gateway.
    return $script.Replace('#__HR_FULL_BEGIN__', '').Replace('#__HR_FULL_END__', '')
}
