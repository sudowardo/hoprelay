$modulePath = Resolve-Path (Join-Path $PSScriptRoot '..\..\src\HopRelay\HopRelay.psd1')
Import-Module $modulePath -Force

InModuleScope HopRelay {
    Describe 'Test-HopRelay diagnosis layering' {
        BeforeAll {
            function Write-TestConfig {
                param([object[]]$Targets, [switch]$NoVpn)
                $gateway = [ordered]@{
                    name='lab-gw'; host='192.0.2.11'; port=22; user='EXAMPLE\alice'; identityFile=$script:identity; socksPort=1080
                }
                if (-not $NoVpn) { $gateway.vpnAdapterPattern='Fortinet*' }
                if ($null -ne $Targets) { $gateway.targets=$Targets }
                @{ schemaVersion=1; gateways=@($gateway) } | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $script:configPath -Encoding utf8
            }

            function Write-MultiGatewayConfig {
                param([object[]]$Gateways)
                @{ schemaVersion=1; gateways=$Gateways } | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $script:configPath -Encoding utf8
            }

            function Decode-RemoteCommand {
                param([string]$Command)
                if ($Command -match 'EncodedCommand\s+(\S+)$') {
                    return [Text.Encoding]::Unicode.GetString([Convert]::FromBase64String($Matches[1]))
                }
                return $Command
            }

            function New-ProbeJsonResponse {
                param(
                    [bool]$VpnChecked = $true,
                    [AllowNull()]$VpnCount = 1,
                    [AllowNull()]$VpnError = $null,
                    [object[]]$Targets = @()
                )
                $payload = [ordered]@{
                    vpnChecked = $VpnChecked
                    vpnCount = $VpnCount
                    vpnError = $VpnError
                    targets = @($Targets)
                }
                return ($payload | ConvertTo-Json -Compress -Depth 6)
            }
        }

        BeforeEach {
            New-Item -ItemType Directory -Path $TestDrive -Force | Out-Null
            $script:identity = Join-Path $TestDrive 'hoprelay_key'
            Set-Content -LiteralPath $script:identity -Value 'test-placeholder'
            $script:configPath = Join-Path $TestDrive 'config.json'
            Mock Test-HrTcpPort { $true }
        }

        It 'passes all gateway and target checks' {
            Write-TestConfig -Targets @(@{ name='bastion'; host='bastion.example.com'; port=22 })
            Mock Invoke-HrSsh {
                param($Gateway,$RemoteCommand)
                if ($RemoteCommand -eq 'hostname') { return [pscustomobject]@{ ExitCode=0; StdOut='gateway'; StdErr='' } }
                $json = New-ProbeJsonResponse -VpnChecked $true -VpnCount 1 -Targets @(
                    [ordered]@{ name='bastion'; dnsPassed=$true; dnsDetail='198.51.100.10'; tcpPassed=$true; tcpDetail='bastion.example.com:22' }
                )
                return [pscustomobject]@{ ExitCode=0; StdOut=$json; StdErr='' }
            }
            $result = @(Test-HopRelay -ConfigPath $script:configPath)
            @($result | Where-Object Status -eq 'Failed').Count | Should -Be 0
            @($result | Where-Object Status -eq 'Skipped').Count | Should -Be 0
            $result.Check | Should -Be @('IdentityFile','GatewayTcp','GatewayAuth','VpnAdapter','TargetDns','TargetTcp')
            @($result | Where-Object { $_.Check -in @('IdentityFile','GatewayTcp','GatewayAuth','VpnAdapter') -and $null -eq $_.Target }).Count | Should -Be 4
            $result[0].PSObject.TypeNames[0] | Should -Be 'HopRelay.CheckResult'
        }

        It 'batches VPN adapter and multiple target checks into a single PowerShell SSH call' {
            Write-TestConfig -Targets @(
                @{ name='bastion'; host='bastion.example.com'; port=22 },
                @{ name='db'; host='198.51.100.20'; port=5432 },
                @{ name='app'; host='app.example.com'; port=443 }
            )
            $script:sshCommands = New-Object System.Collections.Generic.List[string]
            Mock Invoke-HrSsh {
                param($Gateway,$RemoteCommand)
                $script:sshCommands.Add($RemoteCommand)
                if ($RemoteCommand -eq 'hostname') { return [pscustomobject]@{ ExitCode=0; StdOut='gateway'; StdErr='' } }
                $json = New-ProbeJsonResponse -VpnChecked $true -VpnCount 1 -Targets @(
                    [ordered]@{ name='bastion'; dnsPassed=$true; dnsDetail='198.51.100.10'; tcpPassed=$true; tcpDetail='bastion.example.com:22' },
                    [ordered]@{ name='db'; dnsPassed=$true; dnsDetail='IP literal'; tcpPassed=$true; tcpDetail='198.51.100.20:5432' },
                    [ordered]@{ name='app'; dnsPassed=$true; dnsDetail='198.51.100.30'; tcpPassed=$true; tcpDetail='app.example.com:443' }
                )
                return [pscustomobject]@{ ExitCode=0; StdOut=$json; StdErr='' }
            }

            $result = @(Test-HopRelay -ConfigPath $script:configPath)
            @($result | Where-Object Status -eq 'Passed').Count | Should -Be 10
            $script:sshCommands.Count | Should -Be 2
            $script:sshCommands[0] | Should -Be 'hostname'
            $script:sshCommands[1] | Should -Match '^powershell -NoProfile -NonInteractive -EncodedCommand '

            $decoded = Decode-RemoteCommand -Command $script:sshCommands[1]
            $decoded | Should -Match 'NetworkInterface\]::GetAllNetworkInterfaces\(\)'
            $decoded | Should -Not -Match 'Get-NetAdapter'
        }

        It 'makes zero PowerShell SSH calls when a gateway has no vpnAdapterPattern and no targets' {
            Write-TestConfig -NoVpn
            $script:sshCommands = New-Object System.Collections.Generic.List[string]
            Mock Invoke-HrSsh {
                param($Gateway,$RemoteCommand)
                $script:sshCommands.Add($RemoteCommand)
                return [pscustomobject]@{ ExitCode=0; StdOut='gateway'; StdErr='' }
            }

            $result = @(Test-HopRelay -ConfigPath $script:configPath)
            $result.Check | Should -Be @('IdentityFile','GatewayTcp','GatewayAuth')
            @($result | Where-Object Status -eq 'Passed').Count | Should -Be 3
            $script:sshCommands.Count | Should -Be 1
            $script:sshCommands[0] | Should -Be 'hostname'
        }

        It 'probes only the gateway that owns -Target when -Gateway is omitted' {
            Write-MultiGatewayConfig -Gateways @(
                [ordered]@{
                    name='gw-one'; host='192.0.2.11'; port=22; user='EXAMPLE\alice'; identityFile=$script:identity; vpnAdapterPattern='Fortinet*'
                    targets=@([ordered]@{ name='alpha'; host='alpha.example.com'; port=22 })
                },
                [ordered]@{
                    name='gw-two'; host='192.0.2.12'; port=22; user='EXAMPLE\bob'; identityFile=$script:identity; vpnAdapterPattern='GlobalProtect*'
                    targets=@([ordered]@{ name='beta'; host='beta.example.com'; port=22 })
                }
            )
            $script:probedTcpHosts = New-Object System.Collections.Generic.List[string]
            $script:probedSshGateways = New-Object System.Collections.Generic.List[string]
            Mock Test-HrTcpPort {
                param($HostName,$Port,$TimeoutMilliseconds)
                $script:probedTcpHosts.Add($HostName)
                return $true
            }
            Mock Invoke-HrSsh {
                param($Gateway,$RemoteCommand)
                $script:probedSshGateways.Add($Gateway.name)
                if ($RemoteCommand -eq 'hostname') { return [pscustomobject]@{ ExitCode=0; StdOut='gw-two-host'; StdErr='' } }
                $json = New-ProbeJsonResponse -VpnChecked $true -VpnCount 1 -Targets @(
                    [ordered]@{ name='beta'; dnsPassed=$true; dnsDetail='198.51.100.22'; tcpPassed=$true; tcpDetail='beta.example.com:22' }
                )
                return [pscustomobject]@{ ExitCode=0; StdOut=$json; StdErr='' }
            }

            $result = @(Test-HopRelay -ConfigPath $script:configPath -Target 'beta')
            @($result.Gateway | Select-Object -Unique) | Should -Be @('gw-two')
            @($script:probedTcpHosts) | Should -Be @('192.0.2.12')
            @($script:probedSshGateways | Select-Object -Unique) | Should -Be @('gw-two')
            $result.Check | Should -Be @('IdentityFile','GatewayTcp','GatewayAuth','VpnAdapter','TargetDns','TargetTcp')
        }

        It 'skips every later check when GatewayTcp fails' {
            Write-TestConfig -Targets @(@{ name='bastion'; host='bastion.example.com'; port=22 })
            Mock Test-HrTcpPort { $false }
            Mock Invoke-HrSsh { throw 'Invoke-HrSsh should not be called when GatewayTcp fails' }
            $result = @(Test-HopRelay -ConfigPath $script:configPath)
            $result[1].Status | Should -Be 'Failed'
            $result[1].LikelyCause | Should -Be 'Gateway is off or asleep, its IP changed, or its firewall rule does not allow this client address.'
            @($result | Select-Object -Skip 2 | Where-Object Status -eq 'Skipped').Count | Should -Be ($result.Count - 2)
        }

        It 'maps Permission denied stderr to the authorized-key cause' {
            Write-TestConfig -Targets @(@{ name='bastion'; host='bastion.example.com'; port=22 })
            Mock Invoke-HrSsh { [pscustomobject]@{ ExitCode=255; StdOut=''; StdErr='Permission denied, please try again.' } }
            $auth = @(Test-HopRelay -ConfigPath $script:configPath) | Where-Object Check -eq 'GatewayAuth'
            $auth.Status | Should -Be 'Failed'
            $auth.LikelyCause | Should -Be 'Key is not authorized on the gateway: check administrators_authorized_keys content and ACL.'
        }

        It 'maps host key stderr to the fingerprint-verification cause' {
            Write-TestConfig -Targets @(@{ name='bastion'; host='bastion.example.com'; port=22 })
            Mock Invoke-HrSsh { [pscustomobject]@{ ExitCode=255; StdOut=''; StdErr='Host key verification failed.' } }
            $auth = @(Test-HopRelay -ConfigPath $script:configPath) | Where-Object Check -eq 'GatewayAuth'
            $auth.LikelyCause | Should -Be 'Gateway host key is unknown or changed: connect once interactively and verify the fingerprint.'
        }

        It 'skips targets when the VPN adapter count is zero' {
            Write-TestConfig -Targets @(@{ name='bastion'; host='bastion.example.com'; port=22 })
            Mock Invoke-HrSsh {
                param($Gateway,$RemoteCommand)
                if ($RemoteCommand -eq 'hostname') { return [pscustomobject]@{ ExitCode=0; StdOut='gateway'; StdErr='' } }
                $json = New-ProbeJsonResponse -VpnChecked $true -VpnCount 0 -Targets @()
                return [pscustomobject]@{ ExitCode=0; StdOut=$json; StdErr='' }
            }
            $result = @(Test-HopRelay -ConfigPath $script:configPath)
            $vpn = $result | Where-Object Check -eq 'VpnAdapter'
            $vpn.Status | Should -Be 'Failed'
            $vpn.Detail | Should -Be 'Matching adapters up: 0'
            $vpn.LikelyCause | Should -Be 'VPN is disconnected on the gateway.'
            @($result | Where-Object Target -eq 'bastion' | Where-Object Status -eq 'Skipped').Count | Should -Be 2
        }

        It 'distinguishes adapter-query failure from a disconnected VPN' {
            Write-TestConfig -Targets @(@{ name='bastion'; host='bastion.example.com'; port=22 })
            Mock Invoke-HrSsh {
                param($Gateway,$RemoteCommand)
                if ($RemoteCommand -eq 'hostname') { return [pscustomobject]@{ ExitCode=0; StdOut='gateway'; StdErr='' } }
                $json = New-ProbeJsonResponse -VpnChecked $true -VpnCount $null -VpnError 'NetworkInterface enumeration failed' -Targets @()
                return [pscustomobject]@{ ExitCode=0; StdOut=$json; StdErr='' }
            }
            $result = @(Test-HopRelay -ConfigPath $script:configPath)
            $vpn = $result | Where-Object Check -eq 'VpnAdapter'
            $vpn.Status | Should -Be 'Failed'
            $vpn.LikelyCause | Should -Be 'Could not query network adapters on the gateway; inspect Detail.'
            $vpn.Detail | Should -Be 'NetworkInterface enumeration failed'
            @($result | Where-Object Target -eq 'bastion' | Where-Object Status -eq 'Skipped').Count | Should -Be 2
        }

        It 'handles non-zero exit code from the batched remote probe cleanly' {
            Write-TestConfig -Targets @(@{ name='bastion'; host='bastion.example.com'; port=22 })
            Mock Invoke-HrSsh {
                param($Gateway,$RemoteCommand)
                if ($RemoteCommand -eq 'hostname') { return [pscustomobject]@{ ExitCode=0; StdOut='gateway'; StdErr='' } }
                return [pscustomobject]@{ ExitCode=124; StdOut=''; StdErr='SSH command timed out after 15000 ms.' }
            }
            $result = @(Test-HopRelay -ConfigPath $script:configPath)
            $vpn = $result | Where-Object Check -eq 'VpnAdapter'
            $vpn.Status | Should -Be 'Failed'
            $vpn.Detail | Should -Be 'SSH command timed out after 15000 ms.'
            $vpn.LikelyCause | Should -Be 'Could not query network adapters on the gateway; inspect Detail.'
            @($result | Where-Object Target -eq 'bastion' | Where-Object Status -eq 'Skipped').Count | Should -Be 2
        }

        It 'handles invalid JSON from the batched remote probe when no VPN pattern is configured' {
            Write-TestConfig -NoVpn -Targets @(@{ name='bastion'; host='bastion.example.com'; port=22 })
            Mock Invoke-HrSsh {
                param($Gateway,$RemoteCommand)
                if ($RemoteCommand -eq 'hostname') { return [pscustomobject]@{ ExitCode=0; StdOut='gateway'; StdErr='' } }
                return [pscustomobject]@{ ExitCode=0; StdOut='not-json{'; StdErr='' }
            }
            $result = @(Test-HopRelay -ConfigPath $script:configPath)
            $dns = $result | Where-Object Check -eq 'TargetDns'
            $tcp = $result | Where-Object Check -eq 'TargetTcp'
            $dns.Status | Should -Be 'Failed'
            $dns.Detail | Should -Match 'invalid JSON'
            $tcp.Status | Should -Be 'Skipped'
        }

        It 'does not skip another target when one target DNS check fails' {
            Write-TestConfig -NoVpn -Targets @(
                @{ name='bad'; host='bad.example.com'; port=22 },
                @{ name='good'; host='good.example.com'; port=22 }
            )
            Mock Invoke-HrSsh {
                param($Gateway,$RemoteCommand)
                if ($RemoteCommand -eq 'hostname') { return [pscustomobject]@{ ExitCode=0; StdOut='gateway'; StdErr='' } }
                $json = New-ProbeJsonResponse -VpnChecked $false -VpnCount $null -Targets @(
                    [ordered]@{ name='bad'; dnsPassed=$false; dnsDetail='no such host'; tcpPassed=$false; tcpDetail='' },
                    [ordered]@{ name='good'; dnsPassed=$true; dnsDetail='198.51.100.10'; tcpPassed=$true; tcpDetail='good.example.com:22' }
                )
                return [pscustomobject]@{ ExitCode=0; StdOut=$json; StdErr='' }
            }
            $result = @(Test-HopRelay -ConfigPath $script:configPath)
            ($result | Where-Object { $_.Target -eq 'bad' -and $_.Check -eq 'TargetDns' }).Status | Should -Be 'Failed'
            ($result | Where-Object { $_.Target -eq 'bad' -and $_.Check -eq 'TargetTcp' }).Status | Should -Be 'Skipped'
            ($result | Where-Object { $_.Target -eq 'good' -and $_.Check -eq 'TargetDns' }).Status | Should -Be 'Passed'
            ($result | Where-Object { $_.Target -eq 'good' -and $_.Check -eq 'TargetTcp' }).Status | Should -Be 'Passed'
        }

        It 'passes target DNS as an IP literal without a remote DNS lookup' {
            Write-TestConfig -NoVpn -Targets @(@{ name='literal'; host='198.51.100.10'; port=22 })
            Mock Invoke-HrSsh {
                param($Gateway,$RemoteCommand)
                if ($RemoteCommand -eq 'hostname') { return [pscustomobject]@{ ExitCode=0; StdOut='gateway'; StdErr='' } }
                $json = New-ProbeJsonResponse -VpnChecked $false -VpnCount $null -Targets @(
                    [ordered]@{ name='literal'; dnsPassed=$true; dnsDetail='IP literal'; tcpPassed=$true; tcpDetail='198.51.100.10:22' }
                )
                return [pscustomobject]@{ ExitCode=0; StdOut=$json; StdErr='' }
            }
            $dns = @(Test-HopRelay -ConfigPath $script:configPath) | Where-Object Check -eq 'TargetDns'
            $dns.Status | Should -Be 'Passed'
            $dns.Detail | Should -Be 'IP literal'
        }

        It 'throws for unknown gateway or target names' {
            Write-TestConfig -Targets @(@{ name='bastion'; host='bastion.example.com'; port=22 })
            { Test-HopRelay -ConfigPath $script:configPath -Gateway 'missing' } | Should -Throw "*Unknown gateway 'missing'*"
            { Test-HopRelay -ConfigPath $script:configPath -Target 'missing' } | Should -Throw "*Unknown target 'missing'*"
        }
    }

    Describe 'New-HrRemoteProbeScript' {
        It 'uses NetworkInterface::GetAllNetworkInterfaces and avoids Get-NetAdapter' {
            $script = New-HrRemoteProbeScript -VpnAdapterPattern 'Fortinet*' -Targets @(
                [pscustomobject]@{ name='bastion'; host='bastion.example.com'; port=22 }
            )
            $script | Should -Match '\[System\.Net\.NetworkInformation\.NetworkInterface\]::GetAllNetworkInterfaces\(\)'
            $script | Should -Not -Match 'Get-NetAdapter'
            $script | Should -Match '\[System\.Diagnostics\.Stopwatch\]::StartNew\(\)'
        }

        It 'executes locally against loopback listener and reports IP literal, open port, and closed port' {
            $openListener = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Loopback, 0)
            $closedListener = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Loopback, 0)
            $openListener.Start()
            $closedListener.Start()
            $openPort = ([System.Net.IPEndPoint]$openListener.LocalEndpoint).Port
            $closedPort = ([System.Net.IPEndPoint]$closedListener.LocalEndpoint).Port
            $closedListener.Stop()

            try {
                $script = New-HrRemoteProbeScript -VpnAdapterPattern $null -TcpTimeoutMilliseconds 1000 -Targets @(
                    [pscustomobject]@{ name='open-loopback'; host='127.0.0.1'; port=$openPort },
                    [pscustomobject]@{ name='closed-loopback'; host='127.0.0.1'; port=$closedPort }
                )
                $rawJson = & ([scriptblock]::Create($script))
                $parsed = $rawJson | ConvertFrom-Json
                $parsed.vpnChecked | Should -Be $false
                $targets = @($parsed.targets)
                $targets.Count | Should -Be 2

                $openEntry = $targets | Where-Object name -eq 'open-loopback'
                $openEntry.dnsPassed | Should -Be $true
                $openEntry.dnsDetail | Should -Be 'IP literal'
                $openEntry.tcpPassed | Should -Be $true
                $openEntry.tcpDetail | Should -Be "127.0.0.1:$openPort"

                $closedEntry = $targets | Where-Object name -eq 'closed-loopback'
                $closedEntry.dnsPassed | Should -Be $true
                $closedEntry.dnsDetail | Should -Be 'IP literal'
                $closedEntry.tcpPassed | Should -Be $false
                $closedEntry.tcpDetail | Should -Not -BeNullOrEmpty
            }
            finally {
                $openListener.Stop()
            }
        }

        It 'skips target probes immediately when vpnAdapterPattern matches zero adapters' {
            $script = New-HrRemoteProbeScript -VpnAdapterPattern 'HopRelayNonExistentVpnAdapterPattern*' -TcpTimeoutMilliseconds 500 -Targets @(
                [pscustomobject]@{ name='should-not-run'; host='127.0.0.1'; port=22 }
            )
            $rawJson = & ([scriptblock]::Create($script))
            $parsed = $rawJson | ConvertFrom-Json
            $parsed.vpnChecked | Should -Be $true
            $parsed.vpnCount | Should -Be 0
            $parsed.vpnError | Should -BeNullOrEmpty
            @($parsed.targets).Count | Should -Be 0
        }

        It 'requires a dot or colon before treating a host as an IP literal' {
            $script = New-HrRemoteProbeScript -VpnAdapterPattern $null -Targets @(
                [pscustomobject]@{ name='numeric'; host='12345'; port=22 }
            )
            $script | Should -Match "host -match '\[\.:\]'"
        }
    }

    Describe 'HopRelay.CheckResult formatting' {
        It 'renders the custom table columns via HopRelay.Format.ps1xml' {
            $item = New-HrCheckResult -GatewayName 'lab-gw' -TargetName 'bastion' -Check 'TargetTcp' -Status 'Passed' -Detail 'bastion.example.com:22' -LikelyCause $null
            $item.PSObject.TypeNames[0] | Should -Be 'HopRelay.CheckResult'
            $rendered = ($item | Out-String)
            $rendered | Should -Match 'Gateway'
            $rendered | Should -Match 'Target'
            $rendered | Should -Match 'Check'
            $rendered | Should -Match 'Status'
            $rendered | Should -Match 'Detail'
            $rendered | Should -Match 'LikelyCause'
        }
    }
}
