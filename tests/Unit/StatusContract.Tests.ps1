$modulePath = Resolve-Path (Join-Path $PSScriptRoot '..\..\src\HopRelay\HopRelay.psd1')
Import-Module $modulePath -Force

InModuleScope HopRelay {
    Describe 'GetStatus bridge contract' {
        BeforeEach {
            $script:testRoot = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
            New-Item -ItemType Directory -Path $script:testRoot -Force | Out-Null
            $script:configPath = Join-Path $script:testRoot 'config.json'
            $script:outDir = Join-Path $script:testRoot 'hoprelay.d'
            # The fixture path is resolved from the module base because InModuleScope hides file-scope variables.
            $moduleBase = (Get-Module HopRelay).ModuleBase
            $fixtureFile = Join-Path $moduleBase '..\..\tests\Unit\Fixtures\status-bridge.json'
            $script:fixture = Get-Content -LiteralPath $fixtureFile -Raw | ConvertFrom-Json
            $gateway = [ordered]@{
                name = 'hp-laptop'
                host = '192.0.2.11'
                port = 22
                user = 'EXAMPLE\alice'
                identityFile = (Join-Path $script:testRoot 'id_ed25519')
                vpnAdapterPattern = 'Fortinet*'
                targets = @(
                    [ordered]@{ name='bastion'; host='bastion.example.com'; port=22; localPort=2222 }
                    [ordered]@{ name='records-db'; host='db.example.com'; port=5432; localPort=5432 }
                )
            }
            $configObject = [ordered]@{ schemaVersion = 1; gateways = @($gateway) }
            Write-HrUtf8NoBomFile -Path $script:configPath -Content ($configObject | ConvertTo-Json -Depth 10)
            Mock Test-HrTcpPort { $true }
            Mock Invoke-HrSsh {
                # The remote script emits every field it can collect, camelCase, as one JSON line.
                $remote = [ordered]@{
                    computerName = 'HP-250-G9'
                    batteryPercent = 64
                    onAcPower = $false
                    lastBootUtc = '2026-11-23T03:12:00.0000000Z'
                    uptimeSeconds = 280800
                    vpnAdaptersUp = 1
                    temperatureCelsius = $null
                    temperatureDetail = 'No ACPI thermal zone is exposed.'
                    pendingRestart = $true
                    sleepOnAcSeconds = 0
                    lidActionOnAc = 0
                    networkKind = 'Wi-Fi'
                    wifiSignalPercent = 78
                    cpuPercent = 12
                    memoryTotalBytes = 16903000064
                    memoryUsedBytes = 10485000000
                    diskTotalBytes = 512000000000
                    diskFreeBytes = 228000000000
                    batteryMinutesRemaining = 130
                    batteryHealthPercent = 86
                    sshdRunning = $true
                    sshdAutomatic = $true
                    firewallAllowedAddress = '192.0.2.20'
                    services = @(
                        [pscustomobject]@{ name='bastion'; reachable=$true }
                        [pscustomobject]@{ name='records-db'; reachable=$false }
                    )
                }
                [pscustomobject]@{ ExitCode=0; StdOut=($remote | ConvertTo-Json -Depth 6 -Compress); StdErr='' }
            }
        }

        It 'exposes exactly the fixture property names through the bridge' {
            $request = [ordered]@{ action='GetStatus'; params=[ordered]@{ configPath=$script:configPath; outputDirectory=$script:outDir } }
            $raw = Invoke-HopRelayBridgeRequest -RequestJson ($request | ConvertTo-Json -Depth 8 -Compress)
            $response = $raw | ConvertFrom-Json
            $response.ok | Should -BeTrue
            $result = $response.data.gateways[0]
            $result.state | Should -Be 'Online'
            $actual = @($result.PSObject.Properties.Name | Sort-Object)
            $expected = @($script:fixture.PSObject.Properties.Name | Sort-Object)
            $missing = @($expected | Where-Object { $actual -notcontains $_ })
            $extra = @($actual | Where-Object { $expected -notcontains $_ })
            ($missing -join ',') | Should -Be '' -Because 'every fixture key must be present in the bridge output'
            ($extra -join ',') | Should -Be '' -Because 'the bridge output must not add keys the GUI does not know'
        }

        It 'exposes exactly the fixture property names in quick mode too' {
            $request = [ordered]@{ action='GetStatus'; params=[ordered]@{ configPath=$script:configPath; outputDirectory=$script:outDir; quick=$true } }
            $raw = Invoke-HopRelayBridgeRequest -RequestJson ($request | ConvertTo-Json -Depth 8 -Compress)
            $response = $raw | ConvertFrom-Json
            $response.ok | Should -BeTrue
            $result = $response.data.gateways[0]
            $actual = @($result.PSObject.Properties.Name | Sort-Object)
            $expected = @($script:fixture.PSObject.Properties.Name | Sort-Object)
            $missing = @($expected | Where-Object { $actual -notcontains $_ })
            $extra = @($actual | Where-Object { $expected -notcontains $_ })
            ($missing -join ',') | Should -Be '' -Because 'a quick response must carry the same key set with the detail readings null'
            ($extra -join ',') | Should -Be '' -Because 'the bridge output must not add keys the GUI does not know'
        }

        It 'keeps services entries to exactly name and reachable' {
            $request = [ordered]@{ action='GetStatus'; params=[ordered]@{ configPath=$script:configPath; outputDirectory=$script:outDir } }
            $raw = Invoke-HopRelayBridgeRequest -RequestJson ($request | ConvertTo-Json -Depth 8 -Compress)
            $response = $raw | ConvertFrom-Json
            $response.data.gateways[0].services.Count | Should -Be 2
            $serviceKeys = @($response.data.gateways[0].services[0].PSObject.Properties.Name | Sort-Object)
            ($serviceKeys -join ',') | Should -Be 'name,reachable'
            $response.data.gateways[0].services[0].name | Should -Be 'bastion'
            $response.data.gateways[0].services[1].reachable | Should -BeFalse
        }
    }
}
