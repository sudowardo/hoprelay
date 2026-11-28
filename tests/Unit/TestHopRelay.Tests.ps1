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

            function Decode-RemoteCommand {
                param([string]$Command)
                if ($Command -match 'EncodedCommand\s+(\S+)$') {
                    return [Text.Encoding]::Unicode.GetString([Convert]::FromBase64String($Matches[1]))
                }
                return $Command
            }

            function Mock-AllRemoteSuccess {
                Mock Invoke-HrSsh {
                    param($Gateway,$RemoteCommand)
                    if ($RemoteCommand -eq 'hostname') { return [pscustomobject]@{ ExitCode=0; StdOut='gateway'; StdErr='' } }
                    $decoded = Decode-RemoteCommand -Command $RemoteCommand
                    if ($decoded -match 'Get-NetAdapter') { return [pscustomobject]@{ ExitCode=0; StdOut='1'; StdErr='' } }
                    if ($decoded -match 'GetHostAddresses') { return [pscustomobject]@{ ExitCode=0; StdOut='198.51.100.10'; StdErr='' } }
                    return [pscustomobject]@{ ExitCode=0; StdOut='connected'; StdErr='' }
                }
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
            Mock-AllRemoteSuccess
            $result = @(Test-HopRelay -ConfigPath $script:configPath)
            @($result | Where-Object Status -eq 'Failed').Count | Should -Be 0
            @($result | Where-Object Status -eq 'Skipped').Count | Should -Be 0
            $result.Check | Should -Be @('IdentityFile','GatewayTcp','GatewayAuth','VpnAdapter','TargetDns','TargetTcp')
            @($result | Where-Object { $_.Check -in @('IdentityFile','GatewayTcp','GatewayAuth','VpnAdapter') -and $null -eq $_.Target }).Count | Should -Be 4
        }

        It 'skips every later check when GatewayTcp fails' {
            Write-TestConfig -Targets @(@{ name='bastion'; host='bastion.example.com'; port=22 })
            Mock Test-HrTcpPort { $false }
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
                return [pscustomobject]@{ ExitCode=0; StdOut='0'; StdErr='' }
            }
            $result = @(Test-HopRelay -ConfigPath $script:configPath)
            ($result | Where-Object Check -eq 'VpnAdapter').Status | Should -Be 'Failed'
            @($result | Where-Object Target -eq 'bastion' | Where-Object Status -eq 'Skipped').Count | Should -Be 2
        }

        It 'distinguishes adapter-query failure from a disconnected VPN' {
            Write-TestConfig -Targets @(@{ name='bastion'; host='bastion.example.com'; port=22 })
            Mock Invoke-HrSsh {
                param($Gateway,$RemoteCommand)
                if ($RemoteCommand -eq 'hostname') { return [pscustomobject]@{ ExitCode=0; StdOut='gateway'; StdErr='' } }
                return [pscustomobject]@{ ExitCode=1; StdOut=''; StdErr='Get-NetAdapter is unavailable' }
            }
            $vpn = @(Test-HopRelay -ConfigPath $script:configPath) | Where-Object Check -eq 'VpnAdapter'
            $vpn.Status | Should -Be 'Failed'
            $vpn.LikelyCause | Should -Be 'Could not query network adapters on the gateway; inspect Detail.'
            $vpn.Detail | Should -Be 'Get-NetAdapter is unavailable'
        }

        It 'does not skip another target when one target DNS check fails' {
            Write-TestConfig -NoVpn -Targets @(
                @{ name='bad'; host='bad.example.com'; port=22 },
                @{ name='good'; host='good.example.com'; port=22 }
            )
            Mock Invoke-HrSsh {
                param($Gateway,$RemoteCommand)
                if ($RemoteCommand -eq 'hostname') { return [pscustomobject]@{ ExitCode=0; StdOut='gateway'; StdErr='' } }
                $decoded = Decode-RemoteCommand -Command $RemoteCommand
                if ($decoded -match 'GetHostAddresses') {
                    if ($decoded -match 'bad\.example\.com') { return [pscustomobject]@{ ExitCode=1; StdOut=''; StdErr='no such host' } }
                    return [pscustomobject]@{ ExitCode=0; StdOut='198.51.100.10'; StdErr='' }
                }
                return [pscustomobject]@{ ExitCode=0; StdOut='connected'; StdErr='' }
            }
            $result = @(Test-HopRelay -ConfigPath $script:configPath)
            ($result | Where-Object { $_.Target -eq 'bad' -and $_.Check -eq 'TargetTcp' }).Status | Should -Be 'Skipped'
            ($result | Where-Object { $_.Target -eq 'good' -and $_.Check -eq 'TargetTcp' }).Status | Should -Be 'Passed'
        }

        It 'passes target DNS as an IP literal without a remote DNS lookup' {
            Write-TestConfig -NoVpn -Targets @(@{ name='literal'; host='198.51.100.10'; port=22 })
            Mock Invoke-HrSsh {
                param($Gateway,$RemoteCommand)
                if ($RemoteCommand -eq 'hostname') { return [pscustomobject]@{ ExitCode=0; StdOut='gateway'; StdErr='' } }
                $decoded = Decode-RemoteCommand -Command $RemoteCommand
                if ($decoded -match 'GetHostAddresses') { throw 'unexpected remote DNS lookup' }
                return [pscustomobject]@{ ExitCode=0; StdOut='connected'; StdErr='' }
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
}
