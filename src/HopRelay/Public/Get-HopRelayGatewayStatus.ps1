function Get-HopRelayGatewayStatus {
    [CmdletBinding()]
    param(
        [string]$ConfigPath = (Join-Path $env:APPDATA 'HopRelay\config.json'),
        [string]$Gateway,
        # Quick mode asks the gateway only for the cheap readings; the detail keys come back null.
        [switch]$Quick
    )
    $gateways = Import-HrConfig -Path $ConfigPath
    if ($Gateway) {
        $selected = @($gateways | Where-Object { $_.name -eq $Gateway })
        if ($selected.Count -eq 0) { throw "Unknown gateway '$Gateway'." }
    } else { $selected = @($gateways) }

    $results = @()
    foreach ($gw in $selected) {
        $status = [pscustomobject]@{
            Gateway = $gw.name
            State = $null
            Detail = $null
            ComputerName = $null
            BatteryPercent = $null
            OnAcPower = $null
            LastBootUtc = $null
            UptimeSeconds = $null
            VpnAdaptersUp = $null
            TemperatureCelsius = $null
            TemperatureDetail = $null
            CollectedAtUtc = $null
            ConnectMs = $null
            PendingRestart = $null
            SleepOnAcSeconds = $null
            LidActionOnAc = $null
            NetworkKind = $null
            WifiSignalPercent = $null
            CpuPercent = $null
            MemoryTotalBytes = $null
            MemoryUsedBytes = $null
            DiskTotalBytes = $null
            DiskFreeBytes = $null
            BatteryMinutesRemaining = $null
            BatteryHealthPercent = $null
            SshdRunning = $null
            SshdAutomatic = $null
            FirewallAllowedAddress = $null
            Services = @()
        }

        $stopwatch = [System.Diagnostics.Stopwatch]::StartNew()
        $portAnswered = Test-HrTcpPort -HostName $gw.host -Port $gw.port -TimeoutMilliseconds 3000
        $stopwatch.Stop()
        if (-not $portAnswered) {
            $status.State = 'Unreachable'
            $status.Detail = "$($gw.host):$($gw.port)"
            $results += $status
            continue
        }

        $status.ConnectMs = [int]$stopwatch.ElapsedMilliseconds
        $status.CollectedAtUtc = [DateTime]::UtcNow.ToString('o')
        $remoteScript = Get-HrStatusRemoteScript -VpnAdapterPattern $gw.vpnAdapterPattern -Targets @($gw.targets) -Quick:$Quick
        try {
            $ssh = Invoke-HrSsh -Gateway $gw -RemoteCommand (Get-HrStdinScriptCommand) -StandardInput (ConvertTo-HrStdinScriptPayload -Script $remoteScript)
        }
        catch {
            $ssh = [pscustomobject]@{ ExitCode=1; StdOut=''; StdErr=$_.Exception.Message }
        }

        if ($ssh.ExitCode -ne 0) {
            $stderr = [string]$ssh.StdErr
            if ($stderr -match 'Host key verification failed') { $status.State = 'UntrustedHostKey' }
            elseif ($stderr -match 'Permission denied') { $status.State = 'AuthFailed' }
            else { $status.State = 'Error' }
            $status.Detail = $stderr.Trim()
            $results += $status
            continue
        }

        $stdout = [string]$ssh.StdOut
        $lines = @(($stdout -split "\r?\n") | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
        $parsed = $null
        $parseFailed = ($lines.Count -eq 0)
        if (-not $parseFailed) {
            try { $parsed = $lines[$lines.Count - 1].Trim() | ConvertFrom-Json -ErrorAction Stop }
            catch { $parseFailed = $true }
        }
        $hasComputerName = ($null -ne $parsed -and @($parsed.PSObject.Properties.Name) -contains 'computerName')
        if ($parseFailed -or -not $hasComputerName) {
            $raw = $stdout.Trim()
            if ($raw.Length -gt 300) { $raw = $raw.Substring(0, 300) }
            $status.State = 'Error'
            $status.Detail = "Gateway status output was not understood. Raw output: $raw"
            $results += $status
            continue
        }

        $status.State = 'Online'
        $status.ComputerName = $parsed.computerName
        $status.BatteryPercent = $parsed.batteryPercent
        $status.OnAcPower = $parsed.onAcPower
        $lastBootUtc = $parsed.lastBootUtc
        # PowerShell 7 converts ISO JSON dates to DateTime while Windows PowerShell 5.1 keeps strings.
        if ($lastBootUtc -is [DateTime]) { $lastBootUtc = $lastBootUtc.ToUniversalTime().ToString('o') }
        $status.LastBootUtc = $lastBootUtc
        $status.UptimeSeconds = $parsed.uptimeSeconds
        $status.VpnAdaptersUp = $parsed.vpnAdaptersUp
        $status.TemperatureCelsius = $parsed.temperatureCelsius
        $status.TemperatureDetail = $parsed.temperatureDetail
        # A gateway answering with an older or partial payload simply lacks these properties, which reads as null.
        $status.PendingRestart = $parsed.pendingRestart
        $status.SleepOnAcSeconds = $parsed.sleepOnAcSeconds
        $status.LidActionOnAc = $parsed.lidActionOnAc
        $status.NetworkKind = $parsed.networkKind
        $status.WifiSignalPercent = $parsed.wifiSignalPercent
        $status.CpuPercent = $parsed.cpuPercent
        $status.MemoryTotalBytes = $parsed.memoryTotalBytes
        $status.MemoryUsedBytes = $parsed.memoryUsedBytes
        $status.DiskTotalBytes = $parsed.diskTotalBytes
        $status.DiskFreeBytes = $parsed.diskFreeBytes
        $status.BatteryMinutesRemaining = $parsed.batteryMinutesRemaining
        $status.BatteryHealthPercent = $parsed.batteryHealthPercent
        $status.SshdRunning = $parsed.sshdRunning
        $status.SshdAutomatic = $parsed.sshdAutomatic
        $status.FirewallAllowedAddress = $parsed.firewallAllowedAddress
        $status.Services = @(foreach ($service in @($parsed.services)) {
            if ($null -ne $service) { [pscustomobject]@{ Name = [string]$service.name; Reachable = ($service.reachable -eq $true) } }
        })
        $results += $status
    }
    return $results
}
