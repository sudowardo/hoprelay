function Test-HrJsonInteger {
    param([AllowNull()]$Value)
    if ($null -eq $Value -or $Value -is [bool]) { return $false }
    $integerTypes = @([byte],[sbyte],[int16],[uint16],[int32],[uint32],[int64],[uint64])
    return ($integerTypes -contains $Value.GetType())
}

function Test-HrConfigString {
    param([AllowNull()]$Value)
    return ($Value -is [string] -and -not [string]::IsNullOrEmpty($Value))
}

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

    $errors = New-Object System.Collections.Generic.List[string]
    $allowedRoot = @('schemaVersion','gateways')
    foreach ($p in $config.PSObject.Properties.Name) {
        if ($allowedRoot -notcontains $p) { $errors.Add("Unknown root property '$p'.") }
    }
    if ($null -eq $config.schemaVersion -or -not (Test-HrJsonInteger -Value $config.schemaVersion) -or $config.schemaVersion -ne 1) {
        $errors.Add('schemaVersion must be 1.')
    }
    $gateways = @($config.gateways)
    if ($null -eq $config.gateways -or $config.gateways -isnot [System.Collections.IEnumerable] -or $config.gateways -is [string] -or $gateways.Count -eq 0) {
        $errors.Add('gateways must be a non-empty array.')
    }

    $namePattern = '^[a-z0-9][a-z0-9-]{0,62}$'
    $adapterPattern = '^[\w .*?()\-]+$'
    $allowedGateway = @('name','host','port','user','identityFile','socksPort','vpnAdapterPattern','targets')
    $allowedTarget = @('name','host','port','user','identityFile','localPort')
    $aliases = @{}
    # socksPort and localPort all bind 127.0.0.1 on the client, so they share one namespace across the whole config.
    $localPorts = @{}
    $result = @()
    $index = 0
    foreach ($gateway in $gateways) {
        $index++
        $label = if ($null -ne $gateway.name) { "gateway '$($gateway.name)'" } else { "gateway at index $($index - 1)" }
        foreach ($p in $gateway.PSObject.Properties.Name) {
            if ($allowedGateway -notcontains $p) { $errors.Add("Unknown property '$p' on $label.") }
        }
        if (-not (Test-HrConfigString -Value $gateway.name) -or $gateway.name -cnotmatch $namePattern) {
            $errors.Add("Invalid name for $label; expected lowercase letters, digits, and hyphens, starting with a letter or digit.")
        }
        else {
            if ($aliases.ContainsKey($gateway.name)) { $errors.Add("Duplicate Host alias '$($gateway.name)'.") }
            else { $aliases[$gateway.name] = $true }
        }
        if (-not (Test-HrConfigString -Value $gateway.host) -or $gateway.host -match '[\s\x00-\x1f\x7f]') {
            $errors.Add("Invalid host for $label; host is required and cannot contain whitespace or control characters.")
        }
        if (-not (Test-HrConfigString -Value $gateway.user) -or $gateway.user -match '\s') {
            $errors.Add("Invalid user for $label; user is required and cannot contain whitespace.")
        }
        if (-not (Test-HrConfigString -Value $gateway.identityFile) -or $gateway.identityFile -match '[\r\n]') {
            $errors.Add("Invalid identityFile for $label; identityFile is required and cannot contain newlines.")
        }
        $port = 22
        if ($null -ne $gateway.port) {
            $n = 0
            if (-not (Test-HrJsonInteger -Value $gateway.port) -or -not [int]::TryParse([string]$gateway.port, [ref]$n) -or $n -lt 1 -or $n -gt 65535) {
                $errors.Add("Invalid port for $label; expected an integer from 1 through 65535.")
            } else { $port = $n }
        }
        $socksPort = $null
        if ($null -ne $gateway.socksPort) {
            $n = 0
            if (-not (Test-HrJsonInteger -Value $gateway.socksPort) -or -not [int]::TryParse([string]$gateway.socksPort, [ref]$n) -or $n -lt 1024 -or $n -gt 65535) {
                $errors.Add("Invalid socksPort for $label; expected an integer from 1024 through 65535.")
            } else {
                $socksPort = $n
                if ($localPorts.ContainsKey($n)) { $errors.Add("Duplicate local port $n.") }
                else { $localPorts[$n] = $true }
            }
        }
        if ($null -ne $gateway.vpnAdapterPattern -and (-not (Test-HrConfigString -Value $gateway.vpnAdapterPattern) -or $gateway.vpnAdapterPattern -cnotmatch $adapterPattern)) {
            $errors.Add("Invalid vpnAdapterPattern for $label.")
        }
        if ($null -ne $socksPort -and -not [string]::IsNullOrEmpty($gateway.name)) {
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
                    $tlabel = if ($null -ne $target.name) { "target '$($target.name)'" } else { "target at index $($tindex - 1) of $label" }
                    foreach ($p in $target.PSObject.Properties.Name) {
                        if ($allowedTarget -notcontains $p) { $errors.Add("Unknown property '$p' on $tlabel.") }
                    }
                    if (-not (Test-HrConfigString -Value $target.name) -or $target.name -cnotmatch $namePattern) {
                        $errors.Add("Invalid name for $tlabel; expected lowercase letters, digits, and hyphens, starting with a letter or digit.")
                    }
                    else {
                        if ($aliases.ContainsKey($target.name)) { $errors.Add("Duplicate Host alias '$($target.name)'.") }
                        else { $aliases[$target.name] = $true }
                    }
                    if (-not (Test-HrConfigString -Value $target.host) -or $target.host -match '[\s\x00-\x1f\x7f]') {
                        $errors.Add("Invalid host for $tlabel; host is required and cannot contain whitespace or control characters.")
                    }
                    $tport = 22
                    if ($null -ne $target.port) {
                        $n = 0
                        if (-not (Test-HrJsonInteger -Value $target.port) -or -not [int]::TryParse([string]$target.port, [ref]$n) -or $n -lt 1 -or $n -gt 65535) {
                            $errors.Add("Invalid port for $tlabel; expected an integer from 1 through 65535.")
                        } else { $tport = $n }
                    }
                    if ($null -ne $target.user -and ($target.user -isnot [string] -or [string]::IsNullOrEmpty($target.user) -or $target.user -match '\s')) {
                        $errors.Add("Invalid user for $tlabel; user cannot contain whitespace.")
                    }
                    if ($null -ne $target.identityFile -and ($target.identityFile -isnot [string] -or [string]::IsNullOrEmpty($target.identityFile) -or $target.identityFile -match '[\r\n]')) {
                        $errors.Add("Invalid identityFile for $tlabel; identityFile cannot contain newlines.")
                    }
                    $localPort = $null
                    if ($null -ne $target.localPort) {
                        $n = 0
                        if (-not (Test-HrJsonInteger -Value $target.localPort) -or -not [int]::TryParse([string]$target.localPort, [ref]$n) -or $n -lt 1024 -or $n -gt 65535) {
                            $errors.Add("Invalid localPort for $tlabel; expected an integer from 1024 through 65535.")
                        } else {
                            $localPort = $n
                            if ($localPorts.ContainsKey($n)) { $errors.Add("Duplicate local port $n.") }
                            else { $localPorts[$n] = $true }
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
