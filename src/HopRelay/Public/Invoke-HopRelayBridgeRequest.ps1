function Invoke-HopRelayBridgeRequest {
    [CmdletBinding()]
    param([Parameter(Mandatory=$true)][string]$RequestJson)
    try {
        $ErrorActionPreference = 'Stop'
        try {
            $request = $RequestJson | ConvertFrom-Json -ErrorAction Stop
        }
        catch {
            throw "Invalid request JSON: $($_.Exception.Message)"
        }
        $action = $null
        if ($null -ne $request -and (@($request.PSObject.Properties.Name) -contains 'action')) {
            $action = [string]$request.action
        }
        if ([string]::IsNullOrWhiteSpace($action)) { throw 'Request is missing action.' }
        $params = $request.params
        if ($null -eq $params) { $params = [pscustomobject]@{} }
        $hasParam = {
            param($Name)
            return (@($params.PSObject.Properties.Name) -contains $Name)
        }

        $hasConfigPath = (& $hasParam 'configPath')
        $hasOutputDirectory = (& $hasParam 'outputDirectory')
        $configPath = Join-Path $env:APPDATA 'HopRelay\config.json'
        if ($hasConfigPath) { $configPath = [string]$params.configPath }
        $outputDirectory = Join-Path ([Environment]::GetFolderPath('UserProfile')) '.ssh\hoprelay.d'
        if ($hasOutputDirectory) { $outputDirectory = [string]$params.outputDirectory }

        switch ($action) {
            'Ping' {
                $moduleVersion = [string]$MyInvocation.MyCommand.Module.Version
                $data = [pscustomobject]@{ message = $params.message; moduleVersion = $moduleVersion }
            }
            'GetConfig' {
                if (-not (Test-Path -LiteralPath $configPath -PathType Leaf)) {
                    $data = [pscustomobject]@{ exists = $false; configPath = $configPath; gateways = @() }
                }
                else {
                    $gateways = @(Import-HrConfig -Path $configPath)
                    $data = [pscustomobject]@{ exists = $true; configPath = $configPath; gateways = @($gateways) }
                }
            }
            'SaveConfig' {
                if (-not (& $hasParam 'config')) { throw 'SaveConfig requires params.config.' }
                $saveParams = @{ ConfigObject = $params.config }
                if ($hasConfigPath) { $saveParams['ConfigPath'] = $configPath }
                if ($hasOutputDirectory) { $saveParams['OutputDirectory'] = $outputDirectory }
                $saveResult = Save-HrConfig @saveParams
                $data = [pscustomobject]@{ configPath = $saveResult.ConfigPath; generatedFiles = @($saveResult.GeneratedFiles) }
            }
            'NewBundle' {
                $bundleParams = @{
                    ClientAddress = [string]$params.clientAddress
                    OutputPath = [string]$params.outputPath
                    Force = $true
                }
                if ($hasConfigPath) { $bundleParams['ConfigPath'] = $configPath }
                if (& $hasParam 'gateway') { $bundleParams['Gateway'] = [string]$params.gateway }
                if ($params.keepAwake -eq $true) { $bundleParams['KeepAwake'] = $true }
                $bundle = New-HopRelayGatewayBundle @bundleParams
                $data = [pscustomobject]@{
                    path = $bundle.Path
                    gateway = $bundle.Gateway
                    allowedClientAddress = $bundle.AllowedClientAddress
                    keepAwake = $bundle.KeepAwake
                }
            }
            'GetStatus' {
                $statusParams = @{}
                if ($hasConfigPath) { $statusParams['ConfigPath'] = $configPath }
                if (& $hasParam 'gateway') { $statusParams['Gateway'] = [string]$params.gateway }
                if (& $hasParam 'quick') { $statusParams['Quick'] = [bool]$params.quick }
                $items = @(Get-HopRelayGatewayStatus @statusParams)
                $mapped = @(foreach ($item in $items) {
                    # Built with @() and stored as a property value so both engines serialize zero or one entry as a JSON array.
                    $services = @(foreach ($service in @($item.Services)) {
                        if ($null -ne $service) { [pscustomobject]@{ name = $service.Name; reachable = $service.Reachable } }
                    })
                    [pscustomobject]@{
                        gateway = $item.Gateway
                        state = $item.State
                        detail = $item.Detail
                        computerName = $item.ComputerName
                        batteryPercent = $item.BatteryPercent
                        onAcPower = $item.OnAcPower
                        lastBootUtc = $item.LastBootUtc
                        uptimeSeconds = $item.UptimeSeconds
                        vpnAdaptersUp = $item.VpnAdaptersUp
                        temperatureCelsius = $item.TemperatureCelsius
                        temperatureDetail = $item.TemperatureDetail
                        collectedAtUtc = $item.CollectedAtUtc
                        connectMs = $item.ConnectMs
                        pendingRestart = $item.PendingRestart
                        sleepOnAcSeconds = $item.SleepOnAcSeconds
                        lidActionOnAc = $item.LidActionOnAc
                        networkKind = $item.NetworkKind
                        wifiSignalPercent = $item.WifiSignalPercent
                        cpuPercent = $item.CpuPercent
                        memoryTotalBytes = $item.MemoryTotalBytes
                        memoryUsedBytes = $item.MemoryUsedBytes
                        diskTotalBytes = $item.DiskTotalBytes
                        diskFreeBytes = $item.DiskFreeBytes
                        batteryMinutesRemaining = $item.BatteryMinutesRemaining
                        batteryHealthPercent = $item.BatteryHealthPercent
                        sshdRunning = $item.SshdRunning
                        sshdAutomatic = $item.SshdAutomatic
                        firewallAllowedAddress = $item.FirewallAllowedAddress
                        services = $services
                    }
                })
                $data = [pscustomobject]@{ gateways = @($mapped) }
            }
            'TestPath' {
                $testParams = @{}
                if ($hasConfigPath) { $testParams['ConfigPath'] = $configPath }
                if (& $hasParam 'gateway') { $testParams['Gateway'] = [string]$params.gateway }
                $items = @(Test-HopRelay @testParams)
                $mapped = @($items | ForEach-Object {
                    [pscustomobject]@{
                        gateway = $_.Gateway
                        target = $_.Target
                        check = $_.Check
                        status = $_.Status
                        detail = $_.Detail
                        likelyCause = $_.LikelyCause
                    }
                })
                $data = [pscustomobject]@{ results = @($mapped) }
            }
            'ResetClient' {
                $resetParams = @{}
                if ($hasConfigPath) { $resetParams['ConfigPath'] = $configPath }
                if ($hasOutputDirectory) { $resetParams['OutputDirectory'] = $outputDirectory }
                if ($params.removeKeys -eq $true) { $resetParams['RemoveKeys'] = $true }
                if ($params.whatIf -eq $true) { $resetParams['WhatIf'] = $true }
                $items = @(Reset-HopRelayClient @resetParams)
                $mapped = @($items | ForEach-Object {
                    [pscustomobject]@{ path = $_.Path; kind = $_.Kind; status = $_.Status; detail = $_.Detail }
                })
                $data = [pscustomobject]@{ items = @($mapped) }
            }
            'ShutdownGateway' {
                # The GUI has already asked the user, and a bridge call has nobody to answer a confirmation prompt.
                $stopParams = @{ Confirm = $false }
                if ($hasConfigPath) { $stopParams['ConfigPath'] = $configPath }
                if (& $hasParam 'gateway') { $stopParams['Gateway'] = [string]$params.gateway }
                $stop = Stop-HopRelayGateway @stopParams
                $data = [pscustomobject]@{ gateway = $stop.Gateway; requested = $stop.Requested }
            }
            'GetHostsStatus' {
                $hostsParams = @{}
                if ($hasConfigPath) { $hostsParams['ConfigPath'] = $configPath }
                if (& $hasParam 'hostsPath') { $hostsParams['HostsPath'] = [string]$params.hostsPath }
                $st = Get-HopRelayHostsStatus @hostsParams
                $data = [pscustomobject]@{
                    hostsPath = $st.HostsPath
                    inSync = [bool]$st.InSync
                    desired = @($st.Desired)
                    current = @($st.Current)
                }
            }
            'SyncHosts' {
                $hostsParams = @{ Confirm = $false }
                if ($hasConfigPath) { $hostsParams['ConfigPath'] = $configPath }
                if (& $hasParam 'hostsPath') { $hostsParams['HostsPath'] = [string]$params.hostsPath }
                $st = Sync-HopRelayHostsFile @hostsParams
                $data = [pscustomobject]@{
                    hostsPath = $st.HostsPath
                    inSync = [bool]$st.InSync
                    changed = [bool]$st.Changed
                    desired = @($st.Desired)
                    current = @($st.Current)
                }
            }
            'ClearHosts' {
                $hostsParams = @{ Confirm = $false }
                if (& $hasParam 'hostsPath') { $hostsParams['HostsPath'] = [string]$params.hostsPath }
                $st = Clear-HopRelayHostsFile @hostsParams
                $data = [pscustomobject]@{
                    hostsPath = $st.HostsPath
                    changed = [bool]$st.Changed
                    current = @($st.Current)
                }
            }
            default { throw "Unknown action '$action'." }
        }
        $response = [ordered]@{ ok = $true; data = $data }
    }
    catch {
        $response = [ordered]@{ ok = $false; error = $_.Exception.Message }
    }

    try {
        return ($response | ConvertTo-Json -Depth 8 -Compress)
    }
    catch {
        $fallback = [ordered]@{ ok = $false; error = "Could not serialize bridge response: $($_.Exception.Message)" }
        return ($fallback | ConvertTo-Json -Depth 8 -Compress)
    }
}
