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
    $allowedTarget = @('name','host','port','user','identityFile','localPort')
    $aliases = @{}
    # socksPort and localPort all bind 127.0.0.1 on the client, so they share one namespace across the whole config.
    $localPorts = @{}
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
                if ($localPorts.ContainsKey($socksPort)) { $errors.Add("Duplicate local port $socksPort.") }
                else { $localPorts[$socksPort] = $true }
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
                    $localPort = $null
                    if ($null -ne $target.localPort) {
                        if (-not (Test-HrPortValue -Value $target.localPort -Min 1024 -Max 65535)) {
                            $errors.Add("Invalid localPort for $tlabel; expected an integer from 1024 through 65535.")
                        }
                        else {
                            $localPort = [int]$target.localPort
                            if ($localPorts.ContainsKey($localPort)) { $errors.Add("Duplicate local port $localPort.") }
                            else { $localPorts[$localPort] = $true }
                        }
                    }
                    $targets += [pscustomobject]@{
                        name = [string]$target.name
                        host = [string]$target.host
                        port = $tport
                        user = if ($null -eq $target.user) { $null } else { [string]$target.user }
                        identityFile = if ($null -eq $target.identityFile) { $null } else { [string]$target.identityFile }
                        localPort = $localPort
                    }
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
