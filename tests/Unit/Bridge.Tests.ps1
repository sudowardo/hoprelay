$modulePath = Resolve-Path (Join-Path $PSScriptRoot '..\..\src\HopRelay\HopRelay.psd1')
Import-Module $modulePath -Force

InModuleScope HopRelay {
    Describe 'Invoke-HopRelayBridgeRequest' {
        BeforeEach {
            $script:testRoot = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
            $script:configDir = Join-Path $script:testRoot 'configdir'
            $script:keyDir = Join-Path $script:testRoot 'keys'
            New-Item -ItemType Directory -Path $script:configDir -Force | Out-Null
            New-Item -ItemType Directory -Path $script:keyDir -Force | Out-Null
            $script:configPath = Join-Path $script:configDir 'config.json'
            $script:outDir = Join-Path $script:testRoot 'hoprelay.d'
            $script:privateKey = Join-Path $script:keyDir 'id_ed25519'
            $script:publicKey = "$script:privateKey.pub"
            $script:pubLine = 'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIEexamplekeymaterial= client'
            Write-HrUtf8NoBomFile -Path $script:privateKey -Content 'private key placeholder'
            Write-HrUtf8NoBomFile -Path $script:publicKey -Content ($script:pubLine + "`n")
            $script:gateway = [ordered]@{
                name = 'lab-gw'
                host = '192.0.2.11'
                port = 22
                user = 'EXAMPLE\alice'
                identityFile = $script:privateKey
            }
            $script:configObject = [ordered]@{ schemaVersion = 1; gateways = @($script:gateway) }
            Save-HrConfig -ConfigObject $script:configObject -ConfigPath $script:configPath -OutputDirectory $script:outDir | Out-Null
        }

        It 'answers Ping with the message and module version as one-line JSON' {
            $request = [ordered]@{ action='Ping'; params=[ordered]@{ message='hello'; configPath=$script:configPath; outputDirectory=$script:outDir } }
            $raw = Invoke-HopRelayBridgeRequest -RequestJson ($request | ConvertTo-Json -Depth 8 -Compress)
            $raw.Contains("`n") | Should -BeFalse
            $raw.Contains("`r") | Should -BeFalse
            $response = $raw | ConvertFrom-Json
            $response.ok | Should -BeTrue
            $response.data.message | Should -Be 'hello'
            $response.data.moduleVersion | Should -Be '0.1.0'
        }

        It 'returns ok false for invalid JSON, missing action, and unknown action' {
            $invalid = Invoke-HopRelayBridgeRequest -RequestJson '{ not json' | ConvertFrom-Json
            $invalid.ok | Should -BeFalse
            $invalid.error | Should -Match 'Invalid request JSON'
            $missing = Invoke-HopRelayBridgeRequest -RequestJson '{"params":{}}' | ConvertFrom-Json
            $missing.ok | Should -BeFalse
            $missing.error | Should -Match 'missing action'
            $unknown = Invoke-HopRelayBridgeRequest -RequestJson '{"action":"DoesNotExist","params":{}}' | ConvertFrom-Json
            $unknown.ok | Should -BeFalse
            $unknown.error | Should -Match 'Unknown action'
        }

        It 'returns a missing config with an empty gateways array' {
            $missingPath = Join-Path $script:testRoot 'absent\config.json'
            $request = [ordered]@{ action='GetConfig'; params=[ordered]@{ configPath=$missingPath; outputDirectory=$script:outDir } }
            $raw = Invoke-HopRelayBridgeRequest -RequestJson ($request | ConvertTo-Json -Depth 8 -Compress)
            $raw.Contains('"gateways":[]') | Should -BeTrue
            $response = $raw | ConvertFrom-Json
            $response.ok | Should -BeTrue
            $response.data.exists | Should -BeFalse
            $response.data.configPath | Should -Be $missingPath
            @($response.data.gateways).Count | Should -Be 0
        }

        It 'round-trips SaveConfig and GetConfig with integer ports and array targets' {
            $target = [ordered]@{ name='bastion'; host='bastion.example.com'; port=22; user='ubuntu' }
            $gateway = [ordered]@{
                name = 'lab-gw'
                host = '192.0.2.11'
                port = 22
                user = 'EXAMPLE\alice'
                identityFile = $script:privateKey
                targets = @($target)
            }
            $config = [ordered]@{ schemaVersion=1; gateways=@($gateway) }
            $request = [ordered]@{ action='SaveConfig'; params=[ordered]@{ config=$config; configPath=$script:configPath; outputDirectory=$script:outDir } }
            $raw = Invoke-HopRelayBridgeRequest -RequestJson ($request | ConvertTo-Json -Depth 8 -Compress)
            $raw.Contains('"generatedFiles":[') | Should -BeTrue
            $response = $raw | ConvertFrom-Json
            $response.ok | Should -BeTrue
            $response.data.configPath | Should -Be $script:configPath
            @($response.data.generatedFiles).Count | Should -Be 1

            $loaded = @(Import-HrConfig -Path $script:configPath)[0]
            ($loaded.port -is [int]) | Should -BeTrue
            @($loaded.targets).Count | Should -Be 1
            ($loaded.targets[0].port -is [int]) | Should -BeTrue

            $getRequest = [ordered]@{ action='GetConfig'; params=[ordered]@{ configPath=$script:configPath; outputDirectory=$script:outDir } }
            $getRaw = Invoke-HopRelayBridgeRequest -RequestJson ($getRequest | ConvertTo-Json -Depth 8 -Compress)
            $getRaw.Contains('"targets":[') | Should -BeTrue
            $getResponse = $getRaw | ConvertFrom-Json
            $getResponse.ok | Should -BeTrue
            $getResponse.data.exists | Should -BeTrue
            @($getResponse.data.gateways).Count | Should -Be 1
            @($getResponse.data.gateways[0].targets).Count | Should -Be 1
        }

        It 'returns ok false when SaveConfig validation fails' {
            $badGateway = [ordered]@{ name='bad'; host='gateway.example.com'; port=22; identityFile='x' }
            $config = [ordered]@{ schemaVersion=1; gateways=@($badGateway) }
            $request = [ordered]@{ action='SaveConfig'; params=[ordered]@{ config=$config; configPath=$script:configPath; outputDirectory=$script:outDir } }
            $response = Invoke-HopRelayBridgeRequest -RequestJson ($request | ConvertTo-Json -Depth 8 -Compress) | ConvertFrom-Json
            $response.ok | Should -BeFalse
            $response.error | Should -Match 'failed validation'
        }

        It 'creates a bundle through NewBundle using TestDrive paths' {
            $zip = Join-Path $script:testRoot 'bundle.zip'
            $request = [ordered]@{ action='NewBundle'; params=[ordered]@{ clientAddress='192.0.2.20'; outputPath=$zip; keepAwake=$true; configPath=$script:configPath; outputDirectory=$script:outDir } }
            $raw = Invoke-HopRelayBridgeRequest -RequestJson ($request | ConvertTo-Json -Depth 8 -Compress)
            $response = $raw | ConvertFrom-Json
            $response.ok | Should -BeTrue
            $response.data.path | Should -Be $zip
            $response.data.gateway | Should -Be 'lab-gw'
            $response.data.allowedClientAddress | Should -Be '192.0.2.20'
            $response.data.keepAwake | Should -BeTrue
            Test-Path -LiteralPath $zip -PathType Leaf | Should -BeTrue
        }

        It 'maps one GetStatus result into a single-element gateways array' {
            $script:getStatusCall = $null
            Mock Get-HopRelayGatewayStatus {
                param($ConfigPath, $Gateway)
                $script:getStatusCall = @{ ConfigPath=$ConfigPath; Gateway=$Gateway }
                return @([pscustomobject]@{
                    Gateway='lab-gw'; State='Online'; Detail=$null; ComputerName='GW01'; BatteryPercent=90; OnAcPower=$true;
                    LastBootUtc='2026-01-02T03:04:05.0000000Z'; UptimeSeconds=100; VpnAdaptersUp=1; TemperatureCelsius=$null;
                    TemperatureDetail='No ACPI thermal zone is exposed.'; CollectedAtUtc='2026-01-02T04:04:05.0000000Z'
                })
            }
            $request = [ordered]@{ action='GetStatus'; params=[ordered]@{ gateway='lab-gw'; configPath=$script:configPath; outputDirectory=$script:outDir } }
            $raw = Invoke-HopRelayBridgeRequest -RequestJson ($request | ConvertTo-Json -Depth 8 -Compress)
            $raw.Contains('"gateways":[{') | Should -BeTrue
            $response = $raw | ConvertFrom-Json
            $response.ok | Should -BeTrue
            $script:getStatusCall.ConfigPath | Should -Be $script:configPath
            $script:getStatusCall.Gateway | Should -Be 'lab-gw'
            @($response.data.gateways).Count | Should -Be 1
            $response.data.gateways[0].gateway | Should -Be 'lab-gw'
            $response.data.gateways[0].state | Should -Be 'Online'
            $response.data.gateways[0].computerName | Should -Be 'GW01'
            $response.data.gateways[0].batteryPercent | Should -Be 90
            $response.data.gateways[0].onAcPower | Should -BeTrue
            $response.data.gateways[0].uptimeSeconds | Should -Be 100
            $response.data.gateways[0].temperatureDetail | Should -Be 'No ACPI thermal zone is exposed.'
        }

        It 'passes quick through to GetStatus only when the request asks for it' {
            $script:getStatusQuick = 'unset'
            Mock Get-HopRelayGatewayStatus {
                param($ConfigPath, $Gateway, $Quick)
                $script:getStatusQuick = [bool]$Quick
                return @()
            }
            $request = [ordered]@{ action='GetStatus'; params=[ordered]@{ configPath=$script:configPath; quick=$true } }
            $response = Invoke-HopRelayBridgeRequest -RequestJson ($request | ConvertTo-Json -Depth 8 -Compress) | ConvertFrom-Json
            $response.ok | Should -BeTrue
            $script:getStatusQuick | Should -BeTrue

            $script:getStatusQuick = 'unset'
            $request = [ordered]@{ action='GetStatus'; params=[ordered]@{ configPath=$script:configPath } }
            $response = Invoke-HopRelayBridgeRequest -RequestJson ($request | ConvertTo-Json -Depth 8 -Compress) | ConvertFrom-Json
            $response.ok | Should -BeTrue
            $script:getStatusQuick | Should -BeFalse
        }

        It 'serializes services as a JSON array for <label>' -ForEach @(
            @{ label='no service'; count=0 }
            @{ label='exactly one service'; count=1 }
            @{ label='two services'; count=2 }
        ) {
            $script:statusServices = @()
            if ($count -ge 1) { $script:statusServices += [pscustomobject]@{ Name='bastion'; Reachable=$true } }
            if ($count -ge 2) { $script:statusServices += [pscustomobject]@{ Name='db'; Reachable=$false } }
            Mock Get-HopRelayGatewayStatus {
                return @([pscustomobject]@{
                    Gateway='lab-gw'; State='Online'; Detail=$null; ComputerName='GW01'; BatteryPercent=90; OnAcPower=$true;
                    LastBootUtc=$null; UptimeSeconds=100; VpnAdaptersUp=1; TemperatureCelsius=$null; TemperatureDetail=$null; CollectedAtUtc=$null;
                    ConnectMs=12; PendingRestart=$false; SleepOnAcSeconds=0; LidActionOnAc=1; NetworkKind='Wi-Fi'; WifiSignalPercent=72; CpuPercent=13;
                    MemoryTotalBytes=17179869184; MemoryUsedBytes=8589934592; DiskTotalBytes=512110190592; DiskFreeBytes=128027547648;
                    BatteryMinutesRemaining=$null; BatteryHealthPercent=88; SshdRunning=$true; SshdAutomatic=$false; FirewallAllowedAddress='192.0.2.20';
                    Services=$script:statusServices
                })
            }
            $request = [ordered]@{ action='GetStatus'; params=[ordered]@{ configPath=$script:configPath } }
            $raw = Invoke-HopRelayBridgeRequest -RequestJson ($request | ConvertTo-Json -Depth 8 -Compress)
            $raw.Contains('"services":[') | Should -BeTrue
            if ($count -eq 0) { $raw.Contains('"services":[]') | Should -BeTrue }
            if ($count -ge 1) { $raw.Contains('"services":[{"name":"bastion","reachable":true}') | Should -BeTrue }
            $gateway = ($raw | ConvertFrom-Json).data.gateways[0]
            @($gateway.services).Count | Should -Be $count
        }

        It 'emits every extended GetStatus field under its contract name' {
            Mock Get-HopRelayGatewayStatus {
                return @([pscustomobject]@{
                    Gateway='lab-gw'; State='Online'; Detail=$null; ComputerName='GW01'; BatteryPercent=90; OnAcPower=$true;
                    LastBootUtc=$null; UptimeSeconds=100; VpnAdaptersUp=1; TemperatureCelsius=$null; TemperatureDetail=$null; CollectedAtUtc=$null;
                    ConnectMs=12; PendingRestart=$true; SleepOnAcSeconds=0; LidActionOnAc=1; NetworkKind='Wi-Fi'; WifiSignalPercent=72; CpuPercent=13;
                    MemoryTotalBytes=17179869184; MemoryUsedBytes=8589934592; DiskTotalBytes=512110190592; DiskFreeBytes=128027547648;
                    BatteryMinutesRemaining=95; BatteryHealthPercent=88; SshdRunning=$true; SshdAutomatic=$false; FirewallAllowedAddress='192.0.2.20';
                    Services=@()
                })
            }
            $request = [ordered]@{ action='GetStatus'; params=[ordered]@{ configPath=$script:configPath } }
            $raw = Invoke-HopRelayBridgeRequest -RequestJson ($request | ConvertTo-Json -Depth 8 -Compress)
            foreach ($fragment in @(
                '"connectMs":12', '"pendingRestart":true', '"sleepOnAcSeconds":0', '"lidActionOnAc":1', '"networkKind":"Wi-Fi"', '"wifiSignalPercent":72',
                '"cpuPercent":13', '"memoryTotalBytes":17179869184', '"memoryUsedBytes":8589934592', '"diskTotalBytes":512110190592', '"diskFreeBytes":128027547648',
                '"batteryMinutesRemaining":95', '"batteryHealthPercent":88', '"sshdRunning":true', '"sshdAutomatic":false', '"firewallAllowedAddress":"192.0.2.20"'
            )) {
                $raw.Contains($fragment) | Should -BeTrue -Because $fragment
            }
        }

        It 'shuts the gateway down through ShutdownGateway without prompting' {
            $script:shutdownCommands = @()
            Mock Invoke-HrSsh {
                param($Gateway, $RemoteCommand)
                $script:shutdownCommands += $RemoteCommand
                return [pscustomobject]@{ ExitCode=0; StdOut=''; StdErr='' }
            }
            $request = [ordered]@{ action='ShutdownGateway'; params=[ordered]@{ gateway='lab-gw'; configPath=$script:configPath } }
            $raw = Invoke-HopRelayBridgeRequest -RequestJson ($request | ConvertTo-Json -Depth 8 -Compress)
            $raw.Contains('"requested":true') | Should -BeTrue
            $response = $raw | ConvertFrom-Json
            $response.ok | Should -BeTrue
            $response.data.gateway | Should -Be 'lab-gw'
            $response.data.requested | Should -BeTrue
            $script:shutdownCommands.Count | Should -Be 1
            $script:shutdownCommands[0] | Should -Match 'shutdown /s /t 5'
        }

        It 'returns ok false with the ssh error text when ShutdownGateway fails' {
            Mock Invoke-HrSsh { [pscustomobject]@{ ExitCode=255; StdOut=''; StdErr="Permission denied (publickey).`r`n" } }
            $request = [ordered]@{ action='ShutdownGateway'; params=[ordered]@{ configPath=$script:configPath } }
            $response = Invoke-HopRelayBridgeRequest -RequestJson ($request | ConvertTo-Json -Depth 8 -Compress) | ConvertFrom-Json
            $response.ok | Should -BeFalse
            $response.error | Should -Be 'Permission denied (publickey).'
        }

        It 'maps TestPath results to camelCase keys' {
            $script:testPathCall = $null
            Mock Test-HopRelay {
                param($ConfigPath, $Gateway, $Target)
                $script:testPathCall = @{ ConfigPath=$ConfigPath; Gateway=$Gateway; Target=$Target }
                return @([pscustomobject]@{ Gateway='lab-gw'; Target=$null; Check='GatewayTcp'; Status='Passed'; Detail='192.0.2.11:22'; LikelyCause=$null })
            }
            $request = [ordered]@{ action='TestPath'; params=[ordered]@{ gateway='lab-gw'; configPath=$script:configPath; outputDirectory=$script:outDir } }
            $raw = Invoke-HopRelayBridgeRequest -RequestJson ($request | ConvertTo-Json -Depth 8 -Compress)
            $response = $raw | ConvertFrom-Json
            $response.ok | Should -BeTrue
            $script:testPathCall.ConfigPath | Should -Be $script:configPath
            $script:testPathCall.Gateway | Should -Be 'lab-gw'
            @($response.data.results).Count | Should -Be 1
            $response.data.results[0].gateway | Should -Be 'lab-gw'
            $response.data.results[0].check | Should -Be 'GatewayTcp'
            $response.data.results[0].status | Should -Be 'Passed'
            $response.data.results[0].detail | Should -Be '192.0.2.11:22'
        }

        It 'omits configPath from delegated calls when the request does not include it' {
            $script:configPathWasBound = $null
            Mock Get-HopRelayGatewayStatus {
                param($ConfigPath, $Gateway)
                $script:configPathWasBound = $PSBoundParameters.ContainsKey('ConfigPath')
                return @()
            }
            $request = [ordered]@{ action='GetStatus'; params=[ordered]@{} }
            $raw = Invoke-HopRelayBridgeRequest -RequestJson ($request | ConvertTo-Json -Depth 8 -Compress)
            $raw.Contains('"gateways":[]') | Should -BeTrue
            $script:configPathWasBound | Should -BeFalse
        }

        It 'previews ResetClient with whatIf without deleting files' {
            $request = [ordered]@{ action='ResetClient'; params=[ordered]@{ removeKeys=$true; whatIf=$true; configPath=$script:configPath; outputDirectory=$script:outDir } }
            $raw = Invoke-HopRelayBridgeRequest -RequestJson ($request | ConvertTo-Json -Depth 8 -Compress)
            $response = $raw | ConvertFrom-Json
            $response.ok | Should -BeTrue
            @($response.data.items | Where-Object { $_.status -eq 'WouldRemove' }).Count | Should -BeGreaterThan 0
            Test-Path -LiteralPath $script:configPath -PathType Leaf | Should -BeTrue
            Test-Path -LiteralPath $script:privateKey -PathType Leaf | Should -BeTrue
            Test-Path -LiteralPath $script:publicKey -PathType Leaf | Should -BeTrue
        }

        It 'resets the client through ResetClient using TestDrive paths' {
            $request = [ordered]@{ action='ResetClient'; params=[ordered]@{ removeKeys=$true; configPath=$script:configPath; outputDirectory=$script:outDir } }
            $raw = Invoke-HopRelayBridgeRequest -RequestJson ($request | ConvertTo-Json -Depth 8 -Compress)
            $response = $raw | ConvertFrom-Json
            $response.ok | Should -BeTrue
            @($response.data.items).Count | Should -BeGreaterThan 0
            $response.data.items[0].path | Should -Not -BeNullOrEmpty
            $response.data.items[0].kind | Should -Not -BeNullOrEmpty
            $response.data.items[0].status | Should -Not -BeNullOrEmpty
            Test-Path -LiteralPath $script:configPath | Should -BeFalse
            Test-Path -LiteralPath $script:privateKey | Should -BeFalse
            Test-Path -LiteralPath $script:publicKey | Should -BeFalse
        }
    }
}
