$modulePath = Resolve-Path (Join-Path $PSScriptRoot '..\..\src\HopRelay\HopRelay.psd1')
Import-Module $modulePath -Force

InModuleScope HopRelay {
    Describe 'Get-HopRelayGatewayStatus' {
        BeforeEach {
            $script:testRoot = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
            New-Item -ItemType Directory -Path $script:testRoot -Force | Out-Null
            $script:configPath = Join-Path $script:testRoot 'config.json'
            $gateway = [ordered]@{
                name = 'lab-gw'
                host = '192.0.2.11'
                port = 22
                user = 'EXAMPLE\alice'
                identityFile = (Join-Path $script:testRoot 'id_ed25519')
                vpnAdapterPattern = 'Fortinet*'
            }
            $configObject = [ordered]@{ schemaVersion = 1; gateways = @($gateway) }
            Write-HrUtf8NoBomFile -Path $script:configPath -Content ($configObject | ConvertTo-Json -Depth 10)
            $script:tcpResult = $true
            $script:sshResult = [pscustomobject]@{ ExitCode=1; StdOut=''; StdErr='generic failure' }
            $script:sshThrow = $null
            $script:sshCalls = @()
            Mock Test-HrTcpPort { $script:tcpResult }
            Mock Invoke-HrSsh {
                param($Gateway, $RemoteCommand)
                $script:sshCalls += @{ Gateway=$Gateway; RemoteCommand=$RemoteCommand }
                if ($script:sshThrow) { throw $script:sshThrow }
                return $script:sshResult
            }
        }

        It 'reports Unreachable without invoking ssh' {
            $script:tcpResult = $false
            $result = @(Get-HopRelayGatewayStatus -ConfigPath $script:configPath)
            $result.Count | Should -Be 1
            $result[0].Gateway | Should -Be 'lab-gw'
            $result[0].State | Should -Be 'Unreachable'
            $result[0].Detail | Should -Be '192.0.2.11:22'
            $result[0].ComputerName | Should -BeNullOrEmpty
            $result[0].BatteryPercent | Should -BeNullOrEmpty
            $result[0].OnAcPower | Should -BeNullOrEmpty
            $result[0].LastBootUtc | Should -BeNullOrEmpty
            $result[0].UptimeSeconds | Should -BeNullOrEmpty
            $result[0].VpnAdaptersUp | Should -BeNullOrEmpty
            $result[0].TemperatureCelsius | Should -BeNullOrEmpty
            $result[0].TemperatureDetail | Should -BeNullOrEmpty
            $result[0].CollectedAtUtc | Should -BeNullOrEmpty
            Should -Not -Invoke Invoke-HrSsh
        }

        It 'maps host key verification failures to UntrustedHostKey' {
            $script:sshResult = [pscustomobject]@{ ExitCode=1; StdOut=''; StdErr='Host key verification failed.' }
            $result = @(Get-HopRelayGatewayStatus -ConfigPath $script:configPath)[0]
            $result.State | Should -Be 'UntrustedHostKey'
            $result.Detail | Should -Be 'Host key verification failed.'
            $result.CollectedAtUtc | Should -Not -BeNullOrEmpty
        }

        It 'maps permission failures to AuthFailed' {
            $script:sshResult = [pscustomobject]@{ ExitCode=255; StdOut=''; StdErr='Permission denied (publickey).' }
            $result = @(Get-HopRelayGatewayStatus -ConfigPath $script:configPath)[0]
            $result.State | Should -Be 'AuthFailed'
            $result.Detail | Should -Be 'Permission denied (publickey).'
        }

        It 'maps other nonzero exits and thrown ssh errors to Error' {
            $result = @(Get-HopRelayGatewayStatus -ConfigPath $script:configPath)[0]
            $result.State | Should -Be 'Error'
            $result.Detail | Should -Be 'generic failure'
            $script:sshThrow = 'ssh executable missing'
            $script:sshCalls = @()
            $thrown = @(Get-HopRelayGatewayStatus -ConfigPath $script:configPath)[0]
            $thrown.State | Should -Be 'Error'
            $thrown.Detail | Should -Be 'ssh executable missing'
        }

        It 'maps every field from successful JSON output' {
            $script:sshResult = [pscustomobject]@{
                ExitCode = 0
                StdOut = '{"computerName":"GW01","batteryPercent":87,"onAcPower":true,"lastBootUtc":"2026-01-02T03:04:05.0000000Z","uptimeSeconds":1234,"vpnAdaptersUp":2,"temperatureCelsius":null,"temperatureDetail":null}'
                StdErr = ''
            }
            $result = @(Get-HopRelayGatewayStatus -ConfigPath $script:configPath)[0]
            $result.State | Should -Be 'Online'
            $result.Detail | Should -BeNullOrEmpty
            $result.ComputerName | Should -Be 'GW01'
            $result.BatteryPercent | Should -Be 87
            $result.OnAcPower | Should -BeTrue
            $result.LastBootUtc | Should -Be '2026-01-02T03:04:05.0000000Z'
            $result.UptimeSeconds | Should -Be 1234
            $result.VpnAdaptersUp | Should -Be 2
            $result.TemperatureCelsius | Should -BeNullOrEmpty
            $result.TemperatureDetail | Should -BeNullOrEmpty
        }

        It 'parses the JSON line when stdout is preceded by noise' {
            $jsonLine = '{"computerName":"GW02","batteryPercent":null,"onAcPower":false,"lastBootUtc":null,"uptimeSeconds":null,"vpnAdaptersUp":null,"temperatureCelsius":41.5,"temperatureDetail":null}'
            $script:sshResult = [pscustomobject]@{
                ExitCode = 0
                StdOut = ("noise from profile`nmore noise`n" + $jsonLine + "`n")
                StdErr = ''
            }
            $result = @(Get-HopRelayGatewayStatus -ConfigPath $script:configPath)[0]
            $result.State | Should -Be 'Online'
            $result.ComputerName | Should -Be 'GW02'
            $result.TemperatureCelsius | Should -Be 41.5
        }

        It 'reports Error when stdout is garbage' {
            $script:sshResult = [pscustomobject]@{ ExitCode=0; StdOut='this is not json'; StdErr='' }
            $result = @(Get-HopRelayGatewayStatus -ConfigPath $script:configPath)[0]
            $result.State | Should -Be 'Error'
            $result.Detail | Should -Match 'not understood'
            $result.Detail | Should -Match 'this is not json'
        }

        It 'sends the exact remote script as the encoded command' {
            $script:sshResult = [pscustomobject]@{ ExitCode=0; StdOut='{"computerName":"GW01"}'; StdErr='' }
            Get-HopRelayGatewayStatus -ConfigPath $script:configPath | Out-Null
            $script:sshCalls.Count | Should -Be 1
            if ($script:sshCalls[0].RemoteCommand -notmatch '^powershell -NoProfile -NonInteractive -EncodedCommand (\S+)$') {
                throw "Unexpected remote command: $($script:sshCalls[0].RemoteCommand)"
            }
            $encoded = $Matches[1]
            $decoded = [Text.Encoding]::Unicode.GetString([Convert]::FromBase64String($encoded))
            $decoded | Should -BeExactly (Get-HrStatusRemoteScript -VpnAdapterPattern 'Fortinet*')
        }
    }

    Describe 'Get-HrStatusRemoteScript' {
        It 'parses without syntax errors and escapes the VPN adapter pattern' {
            $script = Get-HrStatusRemoteScript -VpnAdapterPattern "O'Brien*"
            $tokens = $null
            $parseErrors = $null
            [void][System.Management.Automation.Language.Parser]::ParseInput($script, [ref]$tokens, [ref]$parseErrors)
            @($parseErrors).Count | Should -Be 0
            $script.Contains("O''Brien*") | Should -BeTrue
            $script.Contains('Get-NetAdapter') | Should -BeTrue
        }

        It 'omits Get-NetAdapter when no pattern is supplied' {
            $script = Get-HrStatusRemoteScript
            $script.Contains('Get-NetAdapter') | Should -BeFalse
        }
    }
}
