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
                $items = @(Get-HopRelayGatewayStatus @statusParams)
                $mapped = @($items | ForEach-Object {
                    [pscustomobject]@{
                        gateway = $_.Gateway
                        state = $_.State
                        detail = $_.Detail
                        computerName = $_.ComputerName
                        batteryPercent = $_.BatteryPercent
                        onAcPower = $_.OnAcPower
                        lastBootUtc = $_.LastBootUtc
                        uptimeSeconds = $_.UptimeSeconds
                        vpnAdaptersUp = $_.VpnAdaptersUp
                        temperatureCelsius = $_.TemperatureCelsius
                        temperatureDetail = $_.TemperatureDetail
                        collectedAtUtc = $_.CollectedAtUtc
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
