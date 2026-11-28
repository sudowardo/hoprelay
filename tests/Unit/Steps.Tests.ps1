$modulePath = Resolve-Path (Join-Path $PSScriptRoot '..\..\src\HopRelay\HopRelay.psd1')
Import-Module $modulePath -Force

BeforeAll {
    $global:HopRelayTestRoot = Resolve-Path (Join-Path $PSScriptRoot '..\..')
}

InModuleScope HopRelay {
    Describe 'Firewall step' {
        BeforeEach {
            $script:context = @{ AllowedClientAddress='192.0.2.20'; SshPort=22; PublicKey='ssh-ed25519 AAAA=' }
        }

        It 'is noncompliant when the rule port or address differs or the broad built-in rule is enabled' {
            $rule = [pscustomobject]@{ Enabled='True' }
            Mock Get-HrFirewallRule { param($Name) if ($Name -eq 'HopRelay-SSH-In') { $rule } elseif ($Name -eq 'OpenSSH-Server-In-TCP') { $null } else { $null } }
            Mock Get-HrFirewallRulePortFilter { [pscustomobject]@{ LocalPort=2222 } }
            Mock Get-HrFirewallRuleAddressFilter { [pscustomobject]@{ RemoteAddress='192.0.2.20' } }
            Test-HrFirewallStep -Context $script:context | Should -BeFalse

            Mock Get-HrFirewallRulePortFilter { [pscustomobject]@{ LocalPort=22 } }
            Mock Get-HrFirewallRuleAddressFilter { [pscustomobject]@{ RemoteAddress='192.0.2.21' } }
            Test-HrFirewallStep -Context $script:context | Should -BeFalse

            Mock Get-HrFirewallRuleAddressFilter { [pscustomobject]@{ RemoteAddress='192.0.2.20' } }
            Mock Get-HrFirewallRule { param($Name) if ($Name -eq 'HopRelay-SSH-In') { $rule } elseif ($Name -eq 'OpenSSH-Server-In-TCP') { [pscustomobject]@{ Enabled='True' } } else { $null } }
            Test-HrFirewallStep -Context $script:context | Should -BeFalse
        }

        It 'is noncompliant rather than throwing when the rule port is Any' {
            $rule = [pscustomobject]@{ Enabled='True' }
            Mock Get-HrFirewallRule { param($Name) if ($Name -eq 'HopRelay-SSH-In') { $rule } else { $null } }
            Mock Get-HrFirewallRulePortFilter { [pscustomobject]@{ LocalPort='Any' } }
            Mock Get-HrFirewallRuleAddressFilter { [pscustomobject]@{ RemoteAddress='192.0.2.20' } }
            { Test-HrFirewallStep -Context $script:context } | Should -Not -Throw
            Test-HrFirewallStep -Context $script:context | Should -BeFalse
        }

        It 'is compliant only for the exact rule with the broad built-in rule absent or disabled' {
            $rule = [pscustomobject]@{ Enabled='True' }
            Mock Get-HrFirewallRule { param($Name) if ($Name -eq 'HopRelay-SSH-In') { $rule } elseif ($Name -eq 'OpenSSH-Server-In-TCP') { [pscustomobject]@{ Enabled='False' } } else { $null } }
            Mock Get-HrFirewallRulePortFilter { [pscustomobject]@{ LocalPort=22 } }
            Mock Get-HrFirewallRuleAddressFilter { [pscustomobject]@{ RemoteAddress='192.0.2.20' } }
            Test-HrFirewallStep -Context $script:context | Should -BeTrue
        }

        It 'Undo re-enables the built-in rule only when HopRelay disabled it' {
            Mock Remove-HrFirewallRule { }
            Mock Enable-HrFirewallRule { }
            Undo-HrFirewallStep -Prior @{ builtInWasEnabled=$true }
            Should -Invoke Enable-HrFirewallRule -Times 1 -ParameterFilter { $Name -eq 'OpenSSH-Server-In-TCP' }

            Mock Enable-HrFirewallRule { throw 'unexpected enable' }
            { Undo-HrFirewallStep -Prior @{ builtInWasEnabled=$false } } | Should -Not -Throw
        }
    }

    Describe 'AuthorizedKey content handling' {
        BeforeEach {
            $script:key = 'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIEexamplekeymaterial= client'
            $script:keyPath = Join-Path $TestDrive 'administrators_authorized_keys'
            New-Item -ItemType Directory -Path $TestDrive -Force | Out-Null
            Mock Get-HrAdministratorsAuthorizedKeysPath { $script:keyPath }
            Mock Get-HrFileSddl { 'O:SYG:SYD:P(A;;FA;;;SY)' }
            Mock Set-HrFileSddl { }
            Mock Set-HrAdminOnlyAcl { }
            Mock Test-HrAdminOnlyAcl { $true }
            $script:context = @{ PublicKey=$script:key }
        }

        It 'appends while preserving existing lines and is idempotent' {
            [IO.File]::WriteAllText($script:keyPath, "ssh-rsa AAAA existing`r`n", (New-Object Text.UTF8Encoding $false))
            Set-HrAuthorizedKeyStep -Context $script:context | Out-Null
            $lines = [IO.File]::ReadAllLines($script:keyPath)
            $lines[0] | Should -Be 'ssh-rsa AAAA existing'
            $lines[1] | Should -Be $script:key
            Set-HrAuthorizedKeyStep -Context $script:context | Out-Null
            @([IO.File]::ReadAllLines($script:keyPath)).Count | Should -Be 2
        }

        It 'undo removes only our key line and restores prior ACL when the file existed' {
            [IO.File]::WriteAllText($script:keyPath, "ssh-rsa AAAA existing`r`n$script:key`r`n", (New-Object Text.UTF8Encoding $false))
            $script:setSddl = $null
            Mock Set-HrFileSddl { param($Path,$Sddl) $script:setSddl = $Sddl }
            Undo-HrAuthorizedKeyStep -Prior @{ fileExisted=$true; sddl='PRIOR-SDDL'; publicKey=$script:key }
            [IO.File]::ReadAllText($script:keyPath) | Should -Be "ssh-rsa AAAA existing`r`n"
            $script:setSddl | Should -Be 'PRIOR-SDDL'
        }

        It 'undo does not remove a matching key line that existed before install' {
            [IO.File]::WriteAllText($script:keyPath, "$script:key`r`n", (New-Object Text.UTF8Encoding $false))
            $script:setSddl = $null
            Mock Set-HrFileSddl { param($Path,$Sddl) $script:setSddl = $Sddl }
            Undo-HrAuthorizedKeyStep -Prior @{ fileExisted=$true; sddl='PRIOR-SDDL'; keyWasPresent=$true; publicKey=$script:key }
            [IO.File]::ReadAllText($script:keyPath) | Should -Be "$script:key`r`n"
            $script:setSddl | Should -Be 'PRIOR-SDDL'
        }

        It 'undo deletes the file only when HopRelay created it and no lines remain' {
            [IO.File]::WriteAllText($script:keyPath, "$script:key`r`n", (New-Object Text.UTF8Encoding $false))
            Undo-HrAuthorizedKeyStep -Prior @{ fileExisted=$false; sddl=$null; publicKey=$script:key }
            Test-Path -LiteralPath $script:keyPath | Should -BeFalse

            [IO.File]::WriteAllText($script:keyPath, "ssh-rsa AAAA existing`r`n$script:key`r`n", (New-Object Text.UTF8Encoding $false))
            Undo-HrAuthorizedKeyStep -Prior @{ fileExisted=$false; sddl=$null; publicKey=$script:key }
            Test-Path -LiteralPath $script:keyPath | Should -BeTrue
            [IO.File]::ReadAllText($script:keyPath) | Should -Be "ssh-rsa AAAA existing`r`n"
        }
    }

    Describe 'Sshd step undo' {
        It 'stops the service only if it was stopped before install' {
            Mock Set-HrSshdStartupType { }
            Mock Stop-HrSshdService { }
            Undo-HrSshdStep -Prior @{ startType='Manual'; status='Stopped' }
            Should -Invoke Stop-HrSshdService -Times 1

            Mock Stop-HrSshdService { throw 'unexpected stop' }
            { Undo-HrSshdStep -Prior @{ startType='Automatic'; status='Running' } } | Should -Not -Throw
        }
    }

    Describe 'Power parsing and not-exposed settings' {
        BeforeEach {
            $script:standbyZeroLines = Get-Content -LiteralPath (Join-Path $global:HopRelayTestRoot 'tests\Unit\Fixtures\powercfg-standby-spanish.txt')
            $script:lidMissingLines = Get-Content -LiteralPath (Join-Path $global:HopRelayTestRoot 'tests\Unit\Fixtures\powercfg-lid-missing-spanish.txt')
            $script:powerCalls = @()
            Mock Invoke-HrPowerCfg {
                param($ArgumentList)
                if ($ArgumentList[0] -eq '/query' -and $ArgumentList -contains 'STANDBYIDLE') { return $script:standbyZeroLines }
                if ($ArgumentList[0] -eq '/query' -and $ArgumentList -contains 'LIDACTION') { return $script:lidMissingLines }
                $script:powerCalls += ($ArgumentList -join ' ')
                return @()
            }
        }

        It 'parses AC value language-independently from the captured localized fixture' {
            Get-HrPowerCfgAcValue -Lines $script:standbyZeroLines -SettingName 'STANDBYIDLE' | Should -Be 0
        }

        It 'returns null when a setting is not exposed and throws for one garbled hex value' {
            $result = Get-HrPowerCfgAcValue -Lines $script:lidMissingLines -SettingName 'LIDACTION'
            $null -eq $result | Should -BeTrue
            { Get-HrPowerCfgAcValue -Lines @('garbled 0x00000000') -SettingName 'LIDACTION' } | Should -Throw '*Could not parse AC power value*'
        }

        It 'treats a missing lid setting as compliant when standby is zero' {
            Test-HrPowerStep -Context @{} | Should -BeTrue
        }

        It 'Set skips and warns for an unexposed lid setting while still applying exposed settings' {
            $warnings = $null
            $prior = Set-HrPowerStep -Context @{} -WarningVariable warnings
            $null -eq $prior.lidAc | Should -BeTrue
            $prior.standbyAc | Should -Be 0
            @($script:powerCalls | Where-Object { $_ -like '/setacvalueindex*STANDBYIDLE*' }).Count | Should -Be 1
            @($script:powerCalls | Where-Object { $_ -like '/setacvalueindex*LIDACTION*' }).Count | Should -Be 0
            @($warnings | Where-Object { $_ -match 'LIDACTION is not exposed' }).Count | Should -Be 1
        }

        It 'Undo skips a null lid value' {
            Undo-HrPowerStep -Prior @{ standbyAc=600; lidAc=$null }
            @($script:powerCalls | Where-Object { $_ -like '/setacvalueindex*STANDBYIDLE*600' }).Count | Should -Be 1
            @($script:powerCalls | Where-Object { $_ -like '/setacvalueindex*LIDACTION*' }).Count | Should -Be 0
            @($script:powerCalls | Where-Object { $_ -like '/setactive*' }).Count | Should -Be 1
        }
    }
}
