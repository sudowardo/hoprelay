function Get-HopRelayGatewayStatus {
    [CmdletBinding()]
    param(
        [string]$ConfigPath = (Join-Path $env:APPDATA 'HopRelay\config.json'),
        [string]$Gateway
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
        }

        if (-not (Test-HrTcpPort -HostName $gw.host -Port $gw.port -TimeoutMilliseconds 3000)) {
            $status.State = 'Unreachable'
            $status.Detail = "$($gw.host):$($gw.port)"
            $results += $status
            continue
        }

        $status.CollectedAtUtc = [DateTime]::UtcNow.ToString('o')
        $remoteScript = Get-HrStatusRemoteScript -VpnAdapterPattern $gw.vpnAdapterPattern
        $encoded = ConvertTo-HrEncodedCommand -Script $remoteScript
        $remoteCommand = "powershell -NoProfile -NonInteractive -EncodedCommand $encoded"
        try {
            $ssh = Invoke-HrSsh -Gateway $gw -RemoteCommand $remoteCommand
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
        $results += $status
    }
    return $results
}
