function Stop-HopRelayGateway {
    [CmdletBinding(SupportsShouldProcess=$true, ConfirmImpact='High')]
    param(
        [string]$ConfigPath = (Join-Path $env:APPDATA 'HopRelay\config.json'),
        [string]$Gateway
    )
    $gateways = @(Import-HrConfig -Path $ConfigPath)
    if ($Gateway) {
        $selected = @($gateways | Where-Object { $_.name -eq $Gateway })
        if ($selected.Count -eq 0) { throw "Unknown gateway '$Gateway'." }
        $gatewayConfig = $selected[0]
    }
    else {
        if ($gateways.Count -ne 1) { throw 'The config contains multiple gateways; specify -Gateway.' }
        $gatewayConfig = $gateways[0]
    }

    $requested = $false
    if ($PSCmdlet.ShouldProcess($gatewayConfig.name, 'Shut down the gateway computer')) {
        # The 5 second delay lets ssh return its exit code before the gateway drops the connection.
        $ssh = Invoke-HrSsh -Gateway $gatewayConfig -RemoteCommand 'shutdown /s /t 5'
        if ($ssh.ExitCode -ne 0) {
            $detail = ([string]$ssh.StdErr).Trim()
            if ([string]::IsNullOrEmpty($detail)) { $detail = "ssh exited with code $($ssh.ExitCode)." }
            throw $detail
        }
        $requested = $true
    }
    return [pscustomobject]@{
        Gateway = $gatewayConfig.name
        Requested = $requested
    }
}
