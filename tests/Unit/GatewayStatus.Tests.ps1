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
                param($Gateway, $RemoteCommand, $StandardInput)
                $script:sshCalls += @{ Gateway=$Gateway; RemoteCommand=$RemoteCommand; StandardInput=$StandardInput; HasStandardInput=$PSBoundParameters.ContainsKey('StandardInput') }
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
            ($null -eq $result[0].ConnectMs) | Should -BeTrue
            ($result[0].Services -is [array]) | Should -BeTrue
            $result[0].Services.Count | Should -Be 0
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

        It 'reports ConnectMs as a non-negative integer whenever the port answered, even when ssh then fails' {
            $result = @(Get-HopRelayGatewayStatus -ConfigPath $script:configPath)[0]
            $result.State | Should -Be 'Error'
            ($result.ConnectMs -is [int]) | Should -BeTrue
            $result.ConnectMs | Should -BeGreaterOrEqual 0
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

        It 'leaves the extended fields null and Services empty when an older gateway answers with the original fields only' {
            $script:sshResult = [pscustomobject]@{
                ExitCode = 0
                StdOut = '{"computerName":"GW01","batteryPercent":87,"onAcPower":true,"lastBootUtc":"2026-01-02T03:04:05.0000000Z","uptimeSeconds":1234,"vpnAdaptersUp":2,"temperatureCelsius":null,"temperatureDetail":null}'
                StdErr = ''
            }
            $result = @(Get-HopRelayGatewayStatus -ConfigPath $script:configPath)[0]
            $result.State | Should -Be 'Online'
            foreach ($name in @('PendingRestart','SleepOnAcSeconds','LidActionOnAc','NetworkKind','WifiSignalPercent','CpuPercent','MemoryTotalBytes','MemoryUsedBytes','DiskTotalBytes','DiskFreeBytes','BatteryMinutesRemaining','BatteryHealthPercent','SshdRunning','SshdAutomatic','FirewallAllowedAddress')) {
                ($null -eq $result.$name) | Should -BeTrue -Because $name
            }
            ($result.Services -is [array]) | Should -BeTrue
            $result.Services.Count | Should -Be 0
        }

        It 'is Online with every other reading null when the gateway could only read its computer name' {
            $script:sshResult = [pscustomobject]@{ ExitCode=0; StdOut='{"computerName":"GW01"}'; StdErr='' }
            $result = @(Get-HopRelayGatewayStatus -ConfigPath $script:configPath)[0]
            $result.State | Should -Be 'Online'
            $result.ComputerName | Should -Be 'GW01'
            $always = @('Gateway','State','ComputerName','CollectedAtUtc','ConnectMs','Services')
            $readings = @($result.PSObject.Properties.Name | Where-Object { $always -notcontains $_ })
            $readings.Count | Should -Be 23
            foreach ($name in $readings) {
                ($null -eq $result.$name) | Should -BeTrue -Because $name
            }
            ($result.Services -is [array]) | Should -BeTrue
            $result.Services.Count | Should -Be 0
        }

        It 'maps every extended field from successful JSON output' {
            $script:sshResult = [pscustomobject]@{
                ExitCode = 0
                StdOut = '{"computerName":"GW01","pendingRestart":true,"sleepOnAcSeconds":0,"lidActionOnAc":1,"networkKind":"Wi-Fi","wifiSignalPercent":72,"cpuPercent":13,"memoryTotalBytes":17179869184,"memoryUsedBytes":8589934592,"diskTotalBytes":512110190592,"diskFreeBytes":128027547648,"batteryMinutesRemaining":95,"batteryHealthPercent":88,"sshdRunning":true,"sshdAutomatic":false,"firewallAllowedAddress":"192.0.2.20","services":[{"name":"bastion","reachable":true}]}'
                StdErr = ''
            }
            $result = @(Get-HopRelayGatewayStatus -ConfigPath $script:configPath)[0]
            $result.State | Should -Be 'Online'
            $result.PendingRestart | Should -BeTrue
            $result.SleepOnAcSeconds | Should -Be 0
            ($null -eq $result.SleepOnAcSeconds) | Should -BeFalse
            $result.LidActionOnAc | Should -Be 1
            $result.NetworkKind | Should -Be 'Wi-Fi'
            $result.WifiSignalPercent | Should -Be 72
            $result.CpuPercent | Should -Be 13
            $result.MemoryTotalBytes | Should -Be 17179869184
            $result.MemoryUsedBytes | Should -Be 8589934592
            $result.DiskTotalBytes | Should -Be 512110190592
            $result.DiskFreeBytes | Should -Be 128027547648
            $result.BatteryMinutesRemaining | Should -Be 95
            $result.BatteryHealthPercent | Should -Be 88
            $result.SshdRunning | Should -BeTrue
            $result.SshdAutomatic | Should -BeFalse
            ($null -eq $result.SshdAutomatic) | Should -BeFalse
            $result.FirewallAllowedAddress | Should -Be '192.0.2.20'
            ($result.Services -is [array]) | Should -BeTrue
            $result.Services.Count | Should -Be 1
            $result.Services[0].Name | Should -Be 'bastion'
            $result.Services[0].Reachable | Should -BeTrue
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

        It 'sends the script on stdin and only a short stdin-reading stub on the command line' {
            $target = [ordered]@{ name='bastion'; host='bastion.example.com'; port=2200 }
            $gateway = [ordered]@{ name='lab-gw'; host='192.0.2.11'; port=22; user='EXAMPLE\alice'; identityFile=(Join-Path $script:testRoot 'id_ed25519'); vpnAdapterPattern='Fortinet*'; targets=@($target) }
            Write-HrUtf8NoBomFile -Path $script:configPath -Content ([ordered]@{ schemaVersion=1; gateways=@($gateway) } | ConvertTo-Json -Depth 10)
            $script:sshResult = [pscustomobject]@{ ExitCode=0; StdOut='{"computerName":"GW01"}'; StdErr='' }
            Get-HopRelayGatewayStatus -ConfigPath $script:configPath | Out-Null
            $script:sshCalls.Count | Should -Be 1
            $call = $script:sshCalls[0]
            # sshd hands the command to cmd.exe, which cannot take more than 8191 characters.
            $call.RemoteCommand.Length | Should -BeLessThan 2000
            if ($call.RemoteCommand -notmatch '^powershell -NoProfile -NonInteractive -OutputFormat Text -EncodedCommand (\S+)$') {
                throw "Unexpected remote command: $($call.RemoteCommand)"
            }
            $decoded = [Text.Encoding]::Unicode.GetString([Convert]::FromBase64String($Matches[1]))
            $decoded | Should -Match 'ReadLine\(\)'
            $decoded | Should -Match '#HOPRELAY-END-OF-SCRIPT'
            # End-of-input never arrives on Windows OpenSSH Server for payloads over about 4 KB.
            $decoded | Should -Not -Match 'ReadToEnd'
            # Setting the console encoding throws in a process without a console.
            $decoded | Should -Not -Match 'InputEncoding'
            # Without this the remote stderr comes back wrapped in CLIXML progress records.
            $decoded | Should -Match "^\`$ProgressPreference = 'SilentlyContinue'; "
            $call.HasStandardInput | Should -BeTrue
            $expectedTarget = [pscustomobject]@{ name='bastion'; host='bastion.example.com'; port=2200 }
            $call.StandardInput | Should -BeExactly (ConvertTo-HrStdinScriptPayload -Script (Get-HrStatusRemoteScript -VpnAdapterPattern 'Fortinet*' -Targets @($expectedTarget)))
            $call.StandardInput | Should -Match "`n#HOPRELAY-END-OF-SCRIPT`n$"
            $call.StandardInput.Contains("@{ name = 'bastion'; host = 'bastion.example.com'; port = 2200 }") | Should -BeTrue
        }

        It 'asks the generator for the quick script only when -Quick is set' {
            $target = [ordered]@{ name='bastion'; host='bastion.example.com'; port=2200 }
            $gateway = [ordered]@{ name='lab-gw'; host='192.0.2.11'; port=22; user='EXAMPLE\alice'; identityFile=(Join-Path $script:testRoot 'id_ed25519'); vpnAdapterPattern='Fortinet*'; targets=@($target) }
            Write-HrUtf8NoBomFile -Path $script:configPath -Content ([ordered]@{ schemaVersion=1; gateways=@($gateway) } | ConvertTo-Json -Depth 10)
            $script:sshResult = [pscustomobject]@{ ExitCode=0; StdOut='{"computerName":"GW01"}'; StdErr='' }
            $expectedTarget = [pscustomobject]@{ name='bastion'; host='bastion.example.com'; port=2200 }

            Get-HopRelayGatewayStatus -ConfigPath $script:configPath -Quick | Out-Null
            $script:sshCalls.Count | Should -Be 1
            $expectedQuick = ConvertTo-HrStdinScriptPayload -Script (Get-HrStatusRemoteScript -VpnAdapterPattern 'Fortinet*' -Targets @($expectedTarget) -Quick)
            $script:sshCalls[0].StandardInput | Should -BeExactly $expectedQuick

            $script:sshCalls = @()
            Get-HopRelayGatewayStatus -ConfigPath $script:configPath | Out-Null
            $expectedFull = ConvertTo-HrStdinScriptPayload -Script (Get-HrStatusRemoteScript -VpnAdapterPattern 'Fortinet*' -Targets @($expectedTarget))
            $script:sshCalls[0].StandardInput | Should -BeExactly $expectedFull
            $script:sshCalls[0].StandardInput.Length | Should -BeGreaterThan $expectedQuick.Length
        }
    }

    Describe 'Get-HrStatusRemoteScript' {
        BeforeAll {
            function Get-ScriptParseErrorCount {
                param([string]$Script)
                $tokens = $null
                $parseErrors = $null
                [void][System.Management.Automation.Language.Parser]::ParseInput($Script, [ref]$tokens, [ref]$parseErrors)
                return @($parseErrors).Count
            }
            $script:targetA = [pscustomobject]@{ name='bastion'; host='bastion.example.com'; port=22 }
            $script:targetB = [pscustomobject]@{ name='db'; host='192.0.2.50'; port=5432 }
        }

        It 'parses without syntax errors and leaves no placeholder for <label>' -ForEach @(
            @{ label='no targets'; names=@() }
            @{ label='one target'; names=@('a') }
            @{ label='several targets'; names=@('a','b') }
        ) {
            $targets = @()
            if ($names -contains 'a') { $targets += $script:targetA }
            if ($names -contains 'b') { $targets += $script:targetB }
            $script = Get-HrStatusRemoteScript -VpnAdapterPattern 'Fortinet*' -Targets $targets
            { [scriptblock]::Create($script) } | Should -Not -Throw
            Get-ScriptParseErrorCount -Script $script | Should -Be 0
            $script | Should -Not -Match '__[A-Z_]+__'
            ([regex]::Matches($script, "@\{ name = '")).Count | Should -Be $targets.Count
        }

        It 'embeds a VPN pattern and a target host containing single quotes as doubled literals' {
            $target = [pscustomobject]@{ name='bastion'; host="it's.example.com"; port=22 }
            $script = Get-HrStatusRemoteScript -VpnAdapterPattern "O'Brien*" -Targets @($target)
            Get-ScriptParseErrorCount -Script $script | Should -Be 0
            $script.Contains("-like 'O''Brien*'") | Should -BeTrue
            $script.Contains("host = 'it''s.example.com'") | Should -BeTrue
        }

        It 'does not re-expand placeholder text that arrives inside a config value' {
            $target = [pscustomobject]@{ name='bastion'; host='__FIREWALL_RULE__'; port=22 }
            $script = Get-HrStatusRemoteScript -Targets @($target)
            $script.Contains("host = '__FIREWALL_RULE__'") | Should -BeTrue
        }

        It 'reads the address of the firewall rule the installer creates' {
            $script = Get-HrStatusRemoteScript
            $script.Contains("Get-NetFirewallRule -Name 'HopRelay-SSH-In'") | Should -BeTrue
            $firewallStep = Join-Path $PSScriptRoot '..\..\src\HopRelay\Private\Steps\Firewall.ps1'
            [IO.File]::ReadAllText($firewallStep).Contains("New-HrFirewallRule -Name 'HopRelay-SSH-In'") | Should -BeTrue
        }

        It 'omits the VPN adapter count when no pattern is supplied' {
            $script = Get-HrStatusRemoteScript
            $script.Contains('$r.vpnAdaptersUp =') | Should -BeFalse
            Get-ScriptParseErrorCount -Script $script | Should -Be 0
        }

        It 'quick mode drops the expensive detail readings but keeps the cheap ones' {
            $script = Get-HrStatusRemoteScript -VpnAdapterPattern 'Fortinet*' -Targets @($script:targetA) -Quick
            foreach ($probe in @('Get-NetFirewallRule', 'powercfg', 'netsh', 'Get-CimInstance', 'MSAcpi_ThermalZoneTemperature', 'Win32_PerfRawData_PerfOS_Processor', 'Win32_OperatingSystem', 'Win32_LogicalDisk', 'BatteryFullChargedCapacity', 'Get-NetRoute')) {
                $script.Contains($probe) | Should -BeFalse -Because "quick mode must skip $probe"
            }
            $script | Should -Match 'RebootRequired'
            $script.Contains('Get-NetAdapter') | Should -BeFalse -Because 'quick mode must avoid CIM Get-NetAdapter overhead'
            $script.Contains('vpnAdaptersUp = @([System.Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces()') | Should -BeTrue
            $script.Contains('BatteryLifeRemaining') | Should -BeTrue
            $script.Contains("@{ name = 'bastion'; host = 'bastion.example.com'; port = 22 }") | Should -BeTrue
            $script | Should -Not -Match '__[A-Z_]+__'
            Get-ScriptParseErrorCount -Script $script | Should -Be 0
        }

        It 'full mode keeps every detail reading and measures CPU without the instantaneous load reading' {
            $script = Get-HrStatusRemoteScript -VpnAdapterPattern 'Fortinet*' -Targets @($script:targetA)
            foreach ($probe in @('Get-NetFirewallRule', 'powercfg', 'netsh', 'MSAcpi_ThermalZoneTemperature', 'Win32_OperatingSystem', 'Win32_LogicalDisk', 'BatteryFullChargedCapacity', 'Get-NetRoute', 'Win32_PerfRawData_PerfOS_Processor')) {
                $script.Contains($probe) | Should -BeTrue -Because "full mode must keep $probe"
            }
            $script | Should -Not -Match 'LoadPercentage'
        }

        It 'emits the same ordered key set in both modes' {
            $full = Get-HrStatusRemoteScript -Targets @($script:targetA)
            $quick = Get-HrStatusRemoteScript -Targets @($script:targetA) -Quick
            $keyLine = { param($s) (($s -split "`n") | Where-Object { $_ -match '\$r = \[ordered\]@\{ ' }).Trim() }
            & $keyLine $full | Should -BeExactly (& $keyLine $quick)
        }
    }
}
