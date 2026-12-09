function Import-HrConfig {
    [CmdletBinding()]
    param(
        [string]$Path = (Join-Path $env:APPDATA 'HopRelay\config.json')
    )
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        throw "HopRelay config file not found: $Path"
    }
    try {
        $raw = [IO.File]::ReadAllText($Path)
        $config = $raw | ConvertFrom-Json
    }
    catch {
        throw "HopRelay config file '$Path' is not valid JSON: $($_.Exception.Message)"
    }

    # Check leading '{' as well because ConvertFrom-Json in PowerShell 7 unrolls a single-element root array.
    if (-not (Test-HrJsonObject -Value $config) -or -not $raw.TrimStart().StartsWith('{')) {
        throw "Invalid HopRelay config '$Path':`n - Config root must be a JSON object."
    }

    $errors = New-Object System.Collections.Generic.List[string]
    $allowedRoot = @('schemaVersion','gateways')
    foreach ($p in $config.PSObject.Properties.Name) {
        if ($allowedRoot -notcontains $p) { $errors.Add("Unknown root property '$p'.") }
    }
    if ($null -eq $config.schemaVersion -or -not (Test-HrJsonInteger -Value $config.schemaVersion) -or $config.schemaVersion -ne 1) {
        $errors.Add('schemaVersion must be 1.')
    }

    $hasValidGatewaysArray = ($null -ne $config.gateways -and $config.gateways -is [System.Collections.IEnumerable] -and $config.gateways -isnot [string])
    $gateways = if ($hasValidGatewaysArray) { @($config.gateways) } else { @() }
    if (-not $hasValidGatewaysArray -or $gateways.Count -eq 0) {
        $errors.Add('gateways must be a non-empty array.')
    }

    $allowedGateway = @('name','host','port','user','identityFile','socksPort','vpnAdapterPattern','targets')
    $allowedTarget = @('name','host','port','user','identityFile','localPort','bindAddress','mapHost','localHostname','viaBastion')
    $allowedBastion = @('host','port','user','identityFile','forwardPort','remoteBindHost','openShell')
    $aliases = @{}
    # Local endpoints share (bindAddress, port) across the whole config; socksPort always binds 127.0.0.1.
    $localEndpoints = @{}
    $mappedHostnames = @{}
    $result = @()
    $index = 0
    foreach ($gateway in $gateways) {
        $index++
        $defaultLabel = "gateway at index $($index - 1)"
        if (-not (Test-HrJsonObject -Value $gateway)) {
            $errors.Add("$defaultLabel must be a JSON object.")
            continue
        }
        $label = if (Test-HrConfigString -Value $gateway.name) { "gateway '$($gateway.name)'" } else { $defaultLabel }
        $port = Get-HrValidatedHostPort -Entry $gateway -Label $label -AllowedProperties $allowedGateway -Aliases $aliases -ValidationErrors $errors -RequireUserAndIdentity

        $socksPort = $null
        if ($null -ne $gateway.socksPort) {
            if (-not (Test-HrPortValue -Value $gateway.socksPort -Min 1024 -Max 65535)) {
                $errors.Add("Invalid socksPort for $label; expected an integer from 1024 through 65535.")
            }
            else {
                $socksPort = [int]$gateway.socksPort
                $socksEndpoint = "127.0.0.1:$socksPort"
                if ($localEndpoints.ContainsKey($socksEndpoint)) { $errors.Add("Duplicate local port $socksPort.") }
                else { $localEndpoints[$socksEndpoint] = $true }
            }
        }
        if ($null -ne $gateway.vpnAdapterPattern -and -not (Test-HrVpnAdapterPattern -Value $gateway.vpnAdapterPattern)) {
            $errors.Add("Invalid vpnAdapterPattern for $label.")
        }
        if ($null -ne $socksPort -and (Test-HrAliasName -Value $gateway.name)) {
            $socksAlias = "$($gateway.name)-socks"
            if ($aliases.ContainsKey($socksAlias)) { $errors.Add("Duplicate Host alias '$socksAlias'.") }
            else { $aliases[$socksAlias] = $true }
        }

        $targets = @()
        if ($null -ne $gateway.targets) {
            if ($gateway.targets -isnot [System.Collections.IEnumerable] -or $gateway.targets -is [string]) {
                $errors.Add("targets for $label must be an array.")
            }
            else {
                $tindex = 0
                foreach ($target in $gateway.targets) {
                    $tindex++
                    $defaultTargetLabel = "target at index $($tindex - 1) of $label"
                    if (-not (Test-HrJsonObject -Value $target)) {
                        $errors.Add("$defaultTargetLabel must be a JSON object.")
                        continue
                    }
                    $tlabel = if (Test-HrConfigString -Value $target.name) { "target '$($target.name)'" } else { $defaultTargetLabel }
                    $tport = Get-HrValidatedHostPort -Entry $target -Label $tlabel -AllowedProperties $allowedTarget -Aliases $aliases -ValidationErrors $errors

                    $bindAddress = $null
                    $effectiveBindAddress = '127.0.0.1'
                    if ($null -ne $target.bindAddress) {
                        if (-not (Test-HrLoopbackAddress -Value $target.bindAddress)) {
                            $errors.Add("Invalid bindAddress for $tlabel; expected an IPv4 loopback address in 127.0.0.1-127.255.255.254.")
                        }
                        else {
                            $bindAddress = [string]$target.bindAddress
                            $effectiveBindAddress = $bindAddress
                        }
                    }

                    $localPort = $null
                    if ($null -ne $target.localPort) {
                        $minLocalPort = if ($effectiveBindAddress -eq '127.0.0.1') { 1024 } else { 1 }
                        if (-not (Test-HrPortValue -Value $target.localPort -Min $minLocalPort -Max 65535)) {
                            $errors.Add("Invalid localPort for $tlabel; expected an integer from $minLocalPort through 65535.")
                        }
                        else {
                            $localPort = [int]$target.localPort
                            $endpointKey = "${effectiveBindAddress}:$localPort"
                            if ($localEndpoints.ContainsKey($endpointKey)) {
                                if ($effectiveBindAddress -eq '127.0.0.1') {
                                    $errors.Add("Duplicate local port $localPort.")
                                }
                                else {
                                    $errors.Add("Duplicate local endpoint $endpointKey.")
                                }
                            }
                            else {
                                $localEndpoints[$endpointKey] = $true
                            }
                        }
                    }

                    $mapHost = $false
                    if ($null -ne $target.mapHost) {
                        if ($target.mapHost -isnot [bool]) {
                            $errors.Add("Invalid mapHost for $tlabel; expected a boolean.")
                        }
                        else {
                            $mapHost = [bool]$target.mapHost
                        }
                    }

                    $localHostname = $null
                    if ($null -ne $target.localHostname) {
                        if (-not (Test-HrHostsDomain -Value $target.localHostname)) {
                            $errors.Add("Invalid localHostname for $tlabel; expected a valid hostname (not an IP address or localhost).")
                        }
                        else {
                            $localHostname = [string]$target.localHostname
                        }
                    }

                    if ($mapHost) {
                        $effectiveHostname = if ($null -ne $localHostname) { $localHostname } else { [string]$target.host }
                        if (-not (Test-HrHostsDomain -Value $effectiveHostname)) {
                            $errors.Add("Cannot map host for $tlabel; set localHostname to a valid domain name when host is an IP address.")
                        }
                        else {
                            $hostKey = $effectiveHostname.ToLowerInvariant()
                            if ($mappedHostnames.ContainsKey($hostKey) -and $mappedHostnames[$hostKey] -ne $effectiveBindAddress) {
                                $errors.Add("Conflicting bindAddress for mapped host '$effectiveHostname'.")
                            }
                            else {
                                $mappedHostnames[$hostKey] = $effectiveBindAddress
                            }
                        }
                    }

                    $viaBastion = $null
                    if ($null -ne $target.viaBastion) {
                        if (-not (Test-HrJsonObject -Value $target.viaBastion)) {
                            $errors.Add("viaBastion for $tlabel must be a JSON object.")
                        }
                        else {
                            $b = $target.viaBastion
                            foreach ($bp in $b.PSObject.Properties.Name) {
                                if ($allowedBastion -notcontains $bp) {
                                    $errors.Add("Unknown property '$bp' on viaBastion of $tlabel.")
                                }
                            }
                            if (-not (Test-HrHostValue -Value $b.host)) {
                                $errors.Add("Invalid viaBastion.host for $tlabel; host is required, cannot contain whitespace or control characters, and cannot start with '-'.")
                            }
                            $bPort = 22
                            if ($null -ne $b.port) {
                                if (-not (Test-HrPortValue -Value $b.port -Min 1 -Max 65535)) {
                                    $errors.Add("Invalid viaBastion.port for $tlabel; expected an integer from 1 through 65535.")
                                }
                                else {
                                    $bPort = [int]$b.port
                                }
                            }
                            if (-not (Test-HrUserValue -Value $b.user)) {
                                $errors.Add("Invalid viaBastion.user for $tlabel; user is required, cannot contain whitespace or control characters, and cannot start with '-'.")
                            }
                            if (-not (Test-HrIdentityFileValue -Value $b.identityFile)) {
                                $errors.Add("Invalid viaBastion.identityFile for $tlabel; identityFile is required and cannot contain control characters or double quotes.")
                            }
                            $bForwardPort = 5433
                            if ($null -ne $b.forwardPort) {
                                if (-not (Test-HrPortValue -Value $b.forwardPort -Min 1024 -Max 65535)) {
                                    $errors.Add("Invalid viaBastion.forwardPort for $tlabel; expected an integer from 1024 through 65535.")
                                }
                                else {
                                    $bForwardPort = [int]$b.forwardPort
                                }
                            }
                            $bRemoteBindHost = '127.0.0.1'
                            if ($null -ne $b.remoteBindHost) {
                                if (-not (Test-HrHostValue -Value $b.remoteBindHost)) {
                                    $errors.Add("Invalid viaBastion.remoteBindHost for $tlabel.")
                                }
                                else {
                                    $bRemoteBindHost = [string]$b.remoteBindHost
                                }
                            }
                            $bOpenShell = $false
                            if ($null -ne $b.openShell) {
                                if ($b.openShell -isnot [bool]) {
                                    $errors.Add("Invalid viaBastion.openShell for $tlabel; expected a boolean.")
                                }
                                else {
                                    $bOpenShell = [bool]$b.openShell
                                }
                            }
                            $viaBastion = [pscustomobject]@{
                                host = [string]$b.host
                                port = $bPort
                                user = [string]$b.user
                                identityFile = [string]$b.identityFile
                                forwardPort = $bForwardPort
                                remoteBindHost = $bRemoteBindHost
                                openShell = $bOpenShell
                            }
                        }
                    }

                    $targetObj = [ordered]@{
                        name = [string]$target.name
                        host = [string]$target.host
                        port = $tport
                        user = if ($null -eq $target.user) { $null } else { [string]$target.user }
                        identityFile = if ($null -eq $target.identityFile) { $null } else { [string]$target.identityFile }
                        localPort = $localPort
                    }
                    if ($null -ne $bindAddress) { $targetObj['bindAddress'] = $bindAddress }
                    if ($mapHost) { $targetObj['mapHost'] = $true }
                    if ($null -ne $localHostname) { $targetObj['localHostname'] = $localHostname }
                    if ($null -ne $viaBastion) { $targetObj['viaBastion'] = $viaBastion }
                    $targets += [pscustomobject]$targetObj
                }
            }
        }

        $result += [pscustomobject]@{
            name = [string]$gateway.name
            host = [string]$gateway.host
            port = $port
            user = [string]$gateway.user
            identityFile = [string]$gateway.identityFile
            socksPort = $socksPort
            vpnAdapterPattern = if ($null -eq $gateway.vpnAdapterPattern) { $null } else { [string]$gateway.vpnAdapterPattern }
            targets = $targets
        }
    }
    if ($errors.Count -gt 0) {
        throw "Invalid HopRelay config '$Path':`n - $($errors -join "`n - ")"
    }
    return $result
}
