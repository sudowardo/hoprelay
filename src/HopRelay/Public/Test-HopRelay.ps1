function Test-HopRelay {
    [CmdletBinding()]
    param(
        [string]$ConfigPath = (Join-Path $env:APPDATA 'HopRelay\config.json'),
        [string]$Gateway,
        [string]$Target
    )
    $gateways = Import-HrConfig -Path $ConfigPath
    if ($Gateway) {
        $selected = @($gateways | Where-Object { $_.name -eq $Gateway })
        if ($selected.Count -eq 0) { throw "Unknown gateway '$Gateway'." }
    } else { $selected = @($gateways) }
    if ($Target) {
        $found = $false
        foreach ($g in $selected) {
            if (@($g.targets | Where-Object { $_.name -eq $Target }).Count -gt 0) { $found = $true }
        }
        if (-not $found) { throw "Unknown target '$Target'." }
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

        if ($gw.vpnAdapterPattern) {
            if ($gatewayFailed) {
                $results += & $addResult $null 'VpnAdapter' 'Skipped' $null $skipCause
            } else {
                $pattern = ([string]$gw.vpnAdapterPattern) -replace "'", "''"
                $script = "try { @(Get-NetAdapter | Where-Object { `$_.InterfaceDescription -like '$pattern' -and `$_.Status -eq 'Up' }).Count } catch { [Console]::Error.WriteLine(`$_.Exception.Message); exit 1 }"
                $encoded = ConvertTo-HrEncodedCommand -Script $script
                $vpn = & $invokeSshCheck $gw "powershell -NoProfile -NonInteractive -EncodedCommand $encoded"
                $count = 0
                $countParsed = $false
                if ($vpn.ExitCode -eq 0) { $countParsed = [int]::TryParse(([string]$vpn.StdOut).Trim(), [ref]$count) }
                if ($countParsed -and $count -gt 0) {
                    $results += & $addResult $null 'VpnAdapter' 'Passed' "Matching adapters up: $count" $null
                } elseif ($countParsed -and $count -eq 0) {
                    $results += & $addResult $null 'VpnAdapter' 'Failed' 'Matching adapters up: 0' 'VPN is disconnected on the gateway.'
                    $gatewayFailed = $true
                    $skipCause = 'Skipped because gateway-level check VpnAdapter failed.'
                } else {
                    $detail = ([string]$vpn.StdErr).Trim()
                    if ([string]::IsNullOrEmpty($detail)) { $detail = ([string]$vpn.StdOut).Trim() }
                    $results += & $addResult $null 'VpnAdapter' 'Failed' $detail 'Could not query network adapters on the gateway; inspect Detail.'
                    $gatewayFailed = $true
                    $skipCause = 'Skipped because gateway-level check VpnAdapter failed.'
                }
            }
        }

        foreach ($t in @($gw.targets)) {
            if ($Target -and $t.name -ne $Target) { continue }
            if ($gatewayFailed) {
                $results += & $addResult $t.name 'TargetDns' 'Skipped' $null $skipCause
                $results += & $addResult $t.name 'TargetTcp' 'Skipped' $null $skipCause
                continue
            }
            $targetDnsFailed = $false
            $ip = $null
            if ([System.Net.IPAddress]::TryParse([string]$t.host, [ref]$ip)) {
                $results += & $addResult $t.name 'TargetDns' 'Passed' 'IP literal' $null
            } else {
                $safeHost = ([string]$t.host) -replace "'", "''"
                $script = "try { ([System.Net.Dns]::GetHostAddresses('$safeHost') | ForEach-Object { `$_.IPAddressToString }) -join ' ' } catch { [Console]::Error.WriteLine(`$_.Exception.Message); exit 1 }"
                $encoded = ConvertTo-HrEncodedCommand -Script $script
                $dns = & $invokeSshCheck $gw "powershell -NoProfile -NonInteractive -EncodedCommand $encoded"
                if ($dns.ExitCode -eq 0) {
                    $results += & $addResult $t.name 'TargetDns' 'Passed' ([string]$dns.StdOut).Trim() $null
                } else {
                    $results += & $addResult $t.name 'TargetDns' 'Failed' ([string]$dns.StdErr).Trim() 'Name does not resolve from the gateway: use the FQDN or the IP, or check the VPN DNS.'
                    $targetDnsFailed = $true
                }
            }
            if ($targetDnsFailed) {
                $results += & $addResult $t.name 'TargetTcp' 'Skipped' $null 'Skipped because TargetDns failed for this target.'
                continue
            }
            $safeHost = ([string]$t.host) -replace "'", "''"
            $script = "`$c = New-Object System.Net.Sockets.TcpClient; try { `$a = `$c.BeginConnect('$safeHost', $($t.port), `$null, `$null); if (-not `$a.AsyncWaitHandle.WaitOne(3000, `$false)) { [Console]::Error.WriteLine('timeout after 3 s'); exit 2 }; `$c.EndConnect(`$a); Write-Output 'connected'; exit 0 } catch { [Console]::Error.WriteLine(`$_.Exception.Message); exit 1 } finally { `$c.Close() }"
            $encoded = ConvertTo-HrEncodedCommand -Script $script
            $tcp = & $invokeSshCheck $gw "powershell -NoProfile -NonInteractive -EncodedCommand $encoded"
            if ($tcp.ExitCode -eq 0) {
                $results += & $addResult $t.name 'TargetTcp' 'Passed' "$($t.host):$($t.port)" $null
            } else {
                $results += & $addResult $t.name 'TargetTcp' 'Failed' ([string]$tcp.StdErr).Trim() 'Target is down or the port is filtered by the VPN policy.'
            }
        }
    }
    return $results
}
