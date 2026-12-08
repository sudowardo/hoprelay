<#
.SYNOPSIS
Runs end-to-end connectivity diagnostics for configured HopRelay gateways and targets.

.DESCRIPTION
Validates the local client identity file, TCP reachability and SSH authentication to
each gateway, optional VPN adapter state on the gateway, and target DNS resolution and
TCP reachability from the gateway.

.PARAMETER ConfigPath
Path to the HopRelay client configuration JSON file. Defaults to %APPDATA%\HopRelay\config.json.

.PARAMETER Gateway
Optional gateway alias to filter diagnostics to a single configured gateway.

.PARAMETER Target
Optional target alias to filter diagnostics to a single configured target.

.EXAMPLE
Test-HopRelay

.EXAMPLE
Test-HopRelay -Gateway lab-gw -Target bastion
#>
function Test-HopRelay {
    [CmdletBinding()]
    param(
        [string]$ConfigPath = (Join-Path $env:APPDATA 'HopRelay\config.json'),
        [string]$Gateway,
        [string]$Target
    )
    $ErrorActionPreference = 'Stop'

    $gateways = Import-HrConfig -Path $ConfigPath
    if ($Gateway) {
        $selected = @($gateways | Where-Object { $_.name -eq $Gateway })
        if ($selected.Count -eq 0) { throw "Unknown gateway '$Gateway'." }
    } else { $selected = @($gateways) }
    if ($Target) {
        $matchingGateways = @()
        foreach ($g in $selected) {
            if (@($g.targets | Where-Object { $_.name -eq $Target }).Count -gt 0) {
                $matchingGateways += $g
            }
        }
        if ($matchingGateways.Count -eq 0) { throw "Unknown target '$Target'." }
        $selected = $matchingGateways
    }

    $results = @()
    $invokeSshCheck = {
        param($SshGateway, $RemoteCommand)
        try {
            Invoke-HrSsh -Gateway $SshGateway -RemoteCommand $RemoteCommand
        }
        catch {
            [pscustomobject]@{ ExitCode=1; StdOut=''; StdErr=$_.Exception.Message }
        }
    }
    foreach ($gw in $selected) {
        $addResult = {
            param($TargetName,$Check,$Status,$Detail,$LikelyCause)
            New-HrCheckResult -GatewayName $gw.name -TargetName $TargetName -Check $Check -Status $Status -Detail $Detail -LikelyCause $LikelyCause
        }
        $selectedTargets = @(
            foreach ($t in @($gw.targets)) {
                if (-not $Target -or $t.name -eq $Target) { $t }
            }
        )
        $gatewayFailed = $false
        $skipCause = $null
        $expandedIdentity = Expand-HrHomePath -Path $gw.identityFile
        if (Test-Path -LiteralPath $expandedIdentity -PathType Leaf) {
            $results += & $addResult $null 'IdentityFile' 'Passed' $expandedIdentity $null
        } else {
            $results += & $addResult $null 'IdentityFile' 'Failed' $expandedIdentity 'Key file not found at configured path.'
            $gatewayFailed = $true
            $skipCause = 'Skipped because gateway-level check IdentityFile failed.'
        }

        if ($gatewayFailed) {
            $results += & $addResult $null 'GatewayTcp' 'Skipped' $null $skipCause
        } else {
            if (Test-HrTcpPort -HostName $gw.host -Port $gw.port -TimeoutMilliseconds 3000) {
                $results += & $addResult $null 'GatewayTcp' 'Passed' "$($gw.host):$($gw.port)" $null
            } else {
                $results += & $addResult $null 'GatewayTcp' 'Failed' "$($gw.host):$($gw.port)" 'Gateway is off or asleep, its IP changed, or its firewall rule does not allow this client address.'
                $gatewayFailed = $true
                $skipCause = 'Skipped because gateway-level check GatewayTcp failed.'
            }
        }

        if ($gatewayFailed) {
            $results += & $addResult $null 'GatewayAuth' 'Skipped' $null $skipCause
        } else {
            $auth = & $invokeSshCheck $gw 'hostname'
            if ($auth.ExitCode -eq 0) {
                $results += & $addResult $null 'GatewayAuth' 'Passed' ([string]$auth.StdOut).Trim() $null
            } else {
                $stderr = [string]$auth.StdErr
                $cause = 'SSH authentication or connection failed; inspect Detail for stderr.'
                if ($stderr -match 'Permission denied') { $cause = 'Key is not authorized on the gateway: check administrators_authorized_keys content and ACL.' }
                elseif ($stderr -match 'Host key verification failed') { $cause = 'Gateway host key is unknown or changed: connect once interactively and verify the fingerprint.' }
                $results += & $addResult $null 'GatewayAuth' 'Failed' $stderr.Trim() $cause
                $gatewayFailed = $true
                $skipCause = 'Skipped because gateway-level check GatewayAuth failed.'
            }
        }

        if ($gatewayFailed) {
            if ($gw.vpnAdapterPattern) {
                $results += & $addResult $null 'VpnAdapter' 'Skipped' $null $skipCause
            }
            foreach ($t in $selectedTargets) {
                $results += & $addResult $t.name 'TargetDns' 'Skipped' $null $skipCause
                $results += & $addResult $t.name 'TargetTcp' 'Skipped' $null $skipCause
            }
            continue
        }

        if (-not $gw.vpnAdapterPattern -and $selectedTargets.Count -eq 0) {
            continue
        }

        # Batch VPN and target checks into one PowerShell invocation to minimize gateway startup and SSH overhead.
        $probeScript = New-HrRemoteProbeScript -VpnAdapterPattern $gw.vpnAdapterPattern -Targets $selectedTargets
        $encoded = ConvertTo-HrEncodedCommand -Script $probeScript
        $remote = & $invokeSshCheck $gw "powershell -NoProfile -NonInteractive -EncodedCommand $encoded"

        $probeData = $null
        $probeError = $null
        if ($remote.ExitCode -ne 0) {
            $probeError = ([string]$remote.StdErr).Trim()
            if ([string]::IsNullOrEmpty($probeError)) { $probeError = ([string]$remote.StdOut).Trim() }
            if ([string]::IsNullOrEmpty($probeError)) { $probeError = "Remote probe exited with code $($remote.ExitCode)." }
        } else {
            $rawOut = ([string]$remote.StdOut).Trim()
            if ([string]::IsNullOrEmpty($rawOut)) {
                $probeError = ([string]$remote.StdErr).Trim()
                if ([string]::IsNullOrEmpty($probeError)) { $probeError = 'Remote probe returned empty output.' }
            } else {
                try {
                    $probeData = $rawOut | ConvertFrom-Json
                }
                catch {
                    $probeError = "Remote probe returned invalid JSON: $($_.Exception.Message)"
                }
            }
        }

        if ($null -ne $probeError) {
            if ($gw.vpnAdapterPattern) {
                $results += & $addResult $null 'VpnAdapter' 'Failed' $probeError 'Could not query network adapters on the gateway; inspect Detail.'
                $skipCause = 'Skipped because gateway-level check VpnAdapter failed.'
                foreach ($t in $selectedTargets) {
                    $results += & $addResult $t.name 'TargetDns' 'Skipped' $null $skipCause
                    $results += & $addResult $t.name 'TargetTcp' 'Skipped' $null $skipCause
                }
            } else {
                foreach ($t in $selectedTargets) {
                    $results += & $addResult $t.name 'TargetDns' 'Failed' $probeError 'Remote diagnostic probe failed on the gateway; inspect Detail.'
                    $results += & $addResult $t.name 'TargetTcp' 'Skipped' $null 'Skipped because TargetDns failed for this target.'
                }
            }
            continue
        }

        if ($gw.vpnAdapterPattern) {
            $vpnError = [string]$probeData.vpnError
            if (-not [string]::IsNullOrEmpty($vpnError)) {
                $results += & $addResult $null 'VpnAdapter' 'Failed' $vpnError.Trim() 'Could not query network adapters on the gateway; inspect Detail.'
                $gatewayFailed = $true
                $skipCause = 'Skipped because gateway-level check VpnAdapter failed.'
            } else {
                $count = 0
                $countParsed = ($null -ne $probeData.vpnCount) -and [int]::TryParse([string]$probeData.vpnCount, [ref]$count)
                if ($countParsed -and $count -gt 0) {
                    $results += & $addResult $null 'VpnAdapter' 'Passed' "Matching adapters up: $count" $null
                } elseif ($countParsed -and $count -eq 0) {
                    $results += & $addResult $null 'VpnAdapter' 'Failed' 'Matching adapters up: 0' 'VPN is disconnected on the gateway.'
                    $gatewayFailed = $true
                    $skipCause = 'Skipped because gateway-level check VpnAdapter failed.'
                } else {
                    $results += & $addResult $null 'VpnAdapter' 'Failed' 'Unexpected VPN adapter probe response.' 'Could not query network adapters on the gateway; inspect Detail.'
                    $gatewayFailed = $true
                    $skipCause = 'Skipped because gateway-level check VpnAdapter failed.'
                }
            }
        }

        $targetMap = @{}
        foreach ($entry in @($probeData.targets)) {
            if ($null -ne $entry -and -not [string]::IsNullOrEmpty([string]$entry.name)) {
                $targetMap[[string]$entry.name] = $entry
            }
        }

        foreach ($t in $selectedTargets) {
            if ($gatewayFailed) {
                $results += & $addResult $t.name 'TargetDns' 'Skipped' $null $skipCause
                $results += & $addResult $t.name 'TargetTcp' 'Skipped' $null $skipCause
                continue
            }
            $entry = $targetMap[$t.name]
            if ($null -eq $entry) {
                $results += & $addResult $t.name 'TargetDns' 'Failed' 'Target result missing from remote probe output.' 'Remote diagnostic probe returned incomplete output; inspect Detail.'
                $results += & $addResult $t.name 'TargetTcp' 'Skipped' $null 'Skipped because TargetDns failed for this target.'
                continue
            }
            if ($entry.dnsPassed -eq $true) {
                $results += & $addResult $t.name 'TargetDns' 'Passed' ([string]$entry.dnsDetail).Trim() $null
            } else {
                $results += & $addResult $t.name 'TargetDns' 'Failed' ([string]$entry.dnsDetail).Trim() 'Name does not resolve from the gateway: use the FQDN or the IP, or check the VPN DNS.'
                $results += & $addResult $t.name 'TargetTcp' 'Skipped' $null 'Skipped because TargetDns failed for this target.'
                continue
            }
            if ($entry.tcpPassed -eq $true) {
                $results += & $addResult $t.name 'TargetTcp' 'Passed' "$($t.host):$($t.port)" $null
            } else {
                $results += & $addResult $t.name 'TargetTcp' 'Failed' ([string]$entry.tcpDetail).Trim() 'Target is down or the port is filtered by the VPN policy.'
            }
        }
    }
    return $results
}
