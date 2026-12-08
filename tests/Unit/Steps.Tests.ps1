$modulePath = Resolve-Path (Join-Path $PSScriptRoot '..\..\src\HopRelay\HopRelay.psd1')
Import-Module $modulePath -Force

BeforeAll {
    $global:HopRelayTestRoot = Resolve-Path (Join-Path $PSScriptRoot '..\..')
}

InModuleScope HopRelay {
    Describe 'Firewall step' {
        BeforeEach {
            $script:context = @{ AllowedClientAddress='192.0.2.20'; SshPort=22; PublicKey='ssh-ed25519 AAAA=' }
            $script:compliantRule = [pscustomobject]@{ Enabled='True'; Direction='Inbound'; Action='Allow'; Profile='Any' }
        }

        It 'is noncompliant when the rule port or address differs or the broad built-in rule is enabled' {
            Mock Get-HrFirewallRule { param($Name) if ($Name -eq 'HopRelay-SSH-In') { $script:compliantRule } elseif ($Name -eq 'OpenSSH-Server-In-TCP') { $null } else { $null } }
            Mock Get-HrFirewallRulePortFilter { [pscustomobject]@{ LocalPort=2222; Protocol='TCP' } }
            Mock Get-HrFirewallRuleAddressFilter { [pscustomobject]@{ RemoteAddress='192.0.2.20' } }
            Test-HrFirewallStep -Context $script:context | Should -BeFalse

            Mock Get-HrFirewallRulePortFilter { [pscustomobject]@{ LocalPort=22; Protocol='TCP' } }
            Mock Get-HrFirewallRuleAddressFilter { [pscustomobject]@{ RemoteAddress='192.0.2.21' } }
            Test-HrFirewallStep -Context $script:context | Should -BeFalse

            Mock Get-HrFirewallRuleAddressFilter { [pscustomobject]@{ RemoteAddress='192.0.2.20' } }
            Mock Get-HrFirewallRule { param($Name) if ($Name -eq 'HopRelay-SSH-In') { $script:compliantRule } elseif ($Name -eq 'OpenSSH-Server-In-TCP') { [pscustomobject]@{ Enabled='True' } } else { $null } }
            Test-HrFirewallStep -Context $script:context | Should -BeFalse
        }

        It 'is noncompliant when Direction, Action, Profile, or Protocol drifts' {
            Mock Get-HrFirewallRulePortFilter { [pscustomobject]@{ LocalPort=22; Protocol='TCP' } }
            Mock Get-HrFirewallRuleAddressFilter { [pscustomobject]@{ RemoteAddress='192.0.2.20' } }

            $driftedDirection = [pscustomobject]@{ Enabled='True'; Direction='Outbound'; Action='Allow'; Profile='Any' }
            Mock Get-HrFirewallRule { param($Name) if ($Name -eq 'HopRelay-SSH-In') { $driftedDirection } else { $null } }
            Test-HrFirewallStep -Context $script:context | Should -BeFalse

            $driftedAction = [pscustomobject]@{ Enabled='True'; Direction='Inbound'; Action='Block'; Profile='Any' }
            Mock Get-HrFirewallRule { param($Name) if ($Name -eq 'HopRelay-SSH-In') { $driftedAction } else { $null } }
            Test-HrFirewallStep -Context $script:context | Should -BeFalse

            $driftedProfile = [pscustomobject]@{ Enabled='True'; Direction='Inbound'; Action='Allow'; Profile='Public' }
            Mock Get-HrFirewallRule { param($Name) if ($Name -eq 'HopRelay-SSH-In') { $driftedProfile } else { $null } }
            Test-HrFirewallStep -Context $script:context | Should -BeFalse

            Mock Get-HrFirewallRule { param($Name) if ($Name -eq 'HopRelay-SSH-In') { $script:compliantRule } else { $null } }
            Mock Get-HrFirewallRulePortFilter { [pscustomobject]@{ LocalPort=22; Protocol='UDP' } }
            Test-HrFirewallStep -Context $script:context | Should -BeFalse
        }

        It 'is noncompliant rather than throwing when the rule port is Any' {
            Mock Get-HrFirewallRule { param($Name) if ($Name -eq 'HopRelay-SSH-In') { $script:compliantRule } else { $null } }
            Mock Get-HrFirewallRulePortFilter { [pscustomobject]@{ LocalPort='Any'; Protocol='TCP' } }
            Mock Get-HrFirewallRuleAddressFilter { [pscustomobject]@{ RemoteAddress='192.0.2.20' } }
            { Test-HrFirewallStep -Context $script:context } | Should -Not -Throw
            Test-HrFirewallStep -Context $script:context | Should -BeFalse
        }

        It 'is compliant only for the exact rule with the broad built-in rule absent or disabled' {
            Mock Get-HrFirewallRule { param($Name) if ($Name -eq 'HopRelay-SSH-In') { $script:compliantRule } elseif ($Name -eq 'OpenSSH-Server-In-TCP') { [pscustomobject]@{ Enabled='False' } } else { $null } }
            Mock Get-HrFirewallRulePortFilter { [pscustomobject]@{ LocalPort=22; Protocol='TCP' } }
            Mock Get-HrFirewallRuleAddressFilter { [pscustomobject]@{ RemoteAddress='192.0.2.20' } }
            Test-HrFirewallStep -Context $script:context | Should -BeTrue
        }

        It 'Undo re-enables the built-in rule only when HopRelay disabled it' {
            Mock Get-HrFirewallRule { param($Name) [pscustomobject]@{ Name=$Name; Enabled='False' } }
            Mock Remove-HrFirewallRule { }
            Mock Enable-HrFirewallRule { }
            Undo-HrFirewallStep -Prior @{ builtInWasEnabled=$true }
            Should -Invoke Remove-HrFirewallRule -Times 1 -ParameterFilter { $Name -eq 'HopRelay-SSH-In' }
            Should -Invoke Enable-HrFirewallRule -Times 1 -ParameterFilter { $Name -eq 'OpenSSH-Server-In-TCP' }

            Mock Enable-HrFirewallRule { throw 'unexpected enable' }
            { Undo-HrFirewallStep -Prior @{ builtInWasEnabled=$false } } | Should -Not -Throw
        }

        It 'Undo succeeds when HopRelay-SSH-In is already absent and warns if built-in rule is missing' {
            Mock Get-HrFirewallRule { $null }
            Mock Remove-HrFirewallRule { throw 'unexpected remove' }
            Mock Enable-HrFirewallRule { throw 'unexpected enable' }
            $warnings = $null
            Undo-HrFirewallStep -Prior @{ builtInWasEnabled=$true } -WarningVariable warnings
            @($warnings | Where-Object { $_ -match 'OpenSSH-Server-In-TCP' }).Count | Should -Be 1
        }
    }

    Describe 'AuthorizedKey content handling' {
        BeforeEach {
            $script:key = 'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIEexamplekeymaterial= client'
            $script:keyPath = Join-Path $TestDrive 'administrators_authorized_keys'
            New-Item -ItemType Directory -Path $TestDrive -Force | Out-Null
            Remove-Item -LiteralPath $script:keyPath -Force -ErrorAction SilentlyContinue
            Mock Get-HrAdministratorsAuthorizedKeysPath { $script:keyPath }
            Mock Get-HrFileSddl { 'O:SYG:SYD:P(A;;FA;;;SY)' }
            Mock Set-HrFileSddl { }
            Mock Set-HrAdminOnlyAcl { }
            Mock Test-HrAdminOnlyAcl { $true }
            $script:context = @{ PublicKey=$script:key }
        }

        It 'appends while preserving existing lines and is idempotent' {
            [IO.File]::WriteAllText($script:keyPath, "ssh-rsa AAAA existing`r`n", (New-Object Text.UTF8Encoding $false))
            $prior = Set-HrAuthorizedKeyStep -Context $script:context
            @($prior.addedKeys) | Should -Be @($script:key)
            $lines = [IO.File]::ReadAllLines($script:keyPath)
            $lines[0] | Should -Be 'ssh-rsa AAAA existing'
            $lines[1] | Should -Be $script:key
            $secondPrior = Set-HrAuthorizedKeyStep -Context $script:context
            $secondPrior.keyWasPresent | Should -BeTrue
            @($secondPrior.addedKeys).Count | Should -Be 0
            @([IO.File]::ReadAllLines($script:keyPath)).Count | Should -Be 2
        }

        It 'matches Base64 key blobs case-sensitively in Test and Undo' {
            $upperKey = 'ssh-ed25519 AAAAExampleBlobCase= upper'
            $lowerKey = 'ssh-ed25519 AAAAexampleblobcase= lower'
            Test-HrAuthorizedKeyContent -Lines @($upperKey) -PublicKey $lowerKey | Should -BeFalse
            Test-HrAuthorizedKeyContent -Lines @($upperKey) -PublicKey $upperKey | Should -BeTrue

            [IO.File]::WriteAllText($script:keyPath, "$upperKey`r`n$lowerKey`r`n", (New-Object Text.UTF8Encoding $false))
            Undo-HrAuthorizedKeyStep -Prior @{ fileExisted=$true; sddl='PRIOR-SDDL'; addedKeys=@($lowerKey) }
            [IO.File]::ReadAllText($script:keyPath) | Should -Be "$upperKey`r`n"
        }

        It 'undo removes only our key line and restores prior ACL when the file existed' {
            [IO.File]::WriteAllText($script:keyPath, "ssh-rsa AAAA existing`r`n$script:key`r`n", (New-Object Text.UTF8Encoding $false))
            $script:setSddl = $null
            Mock Set-HrFileSddl { param($Path,$Sddl) $script:setSddl = $Sddl }
            Undo-HrAuthorizedKeyStep -Prior @{ fileExisted=$true; sddl='PRIOR-SDDL'; publicKey=$script:key }
            [IO.File]::ReadAllText($script:keyPath) | Should -Be "ssh-rsa AAAA existing`r`n"
            $script:setSddl | Should -Be 'PRIOR-SDDL'
        }

        It 'undo removes multiple rotated keys recorded in addedKeys and deletes created file when empty' {
            $key2 = 'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIEsecondkeymaterial= rotated'
            [IO.File]::WriteAllText($script:keyPath, "$script:key`r`n$key2`r`n", (New-Object Text.UTF8Encoding $false))
            Undo-HrAuthorizedKeyStep -Prior @{ fileExisted=$false; sddl=$null; keyWasPresent=$false; publicKey=$script:key; addedKeys=@($script:key,$key2) }
            Test-Path -LiteralPath $script:keyPath | Should -BeFalse
        }

        It 'undo throws when neither addedKeys nor publicKey is present' {
            [IO.File]::WriteAllText($script:keyPath, "$script:key`r`n", (New-Object Text.UTF8Encoding $false))
            { Undo-HrAuthorizedKeyStep -Prior @{ fileExisted=$true; sddl='PRIOR-SDDL' } } | Should -Throw '*missing publicKey*'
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

    Describe 'Sshd step' {
        It 'stops the service only if it was stopped before install' {
            Mock Get-HrSshdService { [pscustomobject]@{ StartType='Automatic'; Status='Running' } }
            Mock Set-HrSshdStartupType { }
            Mock Stop-HrSshdService { }
            Undo-HrSshdStep -Prior @{ startType='Manual'; status='Stopped' }
            Should -Invoke Stop-HrSshdService -Times 1

            Mock Stop-HrSshdService { throw 'unexpected stop' }
            { Undo-HrSshdStep -Prior @{ startType='Automatic'; status='Running' } } | Should -Not -Throw
        }

        It 'warns and skips undo when the sshd service is missing' {
            Mock Get-HrSshdService { $null }
            Mock Set-HrSshdStartupType { throw 'unexpected set' }
            Mock Stop-HrSshdService { throw 'unexpected stop' }
            $warnings = $null
            Undo-HrSshdStep -Prior @{ startType='Manual'; status='Stopped' } -WarningVariable warnings
            @($warnings | Where-Object { $_ -match 'sshd service was not found' }).Count | Should -Be 1
        }

        It 'warns when SshPort is non-default and sshd_config does not configure it' {
            Mock Get-HrSshdService { [pscustomobject]@{ StartType='Manual'; Status='Stopped' } }
            Mock Set-HrSshdStartupType { }
            Mock Start-HrSshdService { }
            Mock Get-HrSshdConfigContent { @('#Port 2222', 'PermitRootLogin no') }

            $warnings = $null
            Set-HrSshdStep -Context @{ SshPort=2222 } -WarningVariable warnings | Out-Null
            @($warnings | Where-Object { $_ -match "Port 2222" }).Count | Should -Be 1

            Mock Get-HrSshdConfigContent { @('Port 2222', 'PermitRootLogin no') }
            $warningsConfigured = $null
            Set-HrSshdStep -Context @{ SshPort=2222 } -WarningVariable warningsConfigured | Out-Null
            @($warningsConfigured).Count | Should -Be 0

            Mock Get-HrSshdConfigContent { throw 'should not read sshd_config for port 22' }
            $warningsDefault = $null
            Set-HrSshdStep -Context @{ SshPort=22 } -WarningVariable warningsDefault | Out-Null
            @($warningsDefault).Count | Should -Be 0
        }
    }

    Describe 'Power parsing and not-exposed settings' {
        BeforeEach {
            $script:standbyZeroLines = Get-Content -LiteralPath (Join-Path $global:HopRelayTestRoot 'tests\Unit\Fixtures\powercfg-standby-spanish.txt')
            $script:lidMissingLines = Get-Content -LiteralPath (Join-Path $global:HopRelayTestRoot 'tests\Unit\Fixtures\powercfg-lid-missing-spanish.txt')
            $script:schemeGuid = '381b4222-f694-41f0-9685-ff5bb260df2e'
            $script:powerCalls = @()
            Mock Invoke-HrPowerCfg {
                param($ArgumentList)
                if ($ArgumentList[0] -eq '/getactivescheme') { return @("Power Scheme GUID: $script:schemeGuid  (Balanced)") }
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

        It 'treats a missing lid setting as compliant when standby is zero and warns' {
            $warnings = $null
            Test-HrPowerStep -Context @{} -WarningVariable warnings | Should -BeTrue
            @($warnings | Where-Object { $_ -match 'LIDACTION is not exposed' }).Count | Should -Be 1
        }

        It 'warns for both settings on Modern Standby schemes when neither is exposed' {
            Mock Invoke-HrPowerCfg {
                param($ArgumentList)
                if ($ArgumentList[0] -eq '/query') { return $script:lidMissingLines }
                return @()
            }
            $warnings = $null
            Test-HrPowerStep -Context @{} -WarningVariable warnings | Should -BeTrue
            @($warnings | Where-Object { $_ -match 'STANDBYIDLE is not exposed' }).Count | Should -Be 1
            @($warnings | Where-Object { $_ -match 'LIDACTION is not exposed' }).Count | Should -Be 1
        }

        It 'Set records schemeGuid, skips and warns for an unexposed lid setting while applying exposed settings' {
            $warnings = $null
            $prior = Set-HrPowerStep -Context @{} -WarningVariable warnings
            $prior.schemeGuid | Should -Be $script:schemeGuid
            $null -eq $prior.lidAc | Should -BeTrue
            $prior.standbyAc | Should -Be 0
            @($script:powerCalls | Where-Object { $_ -eq "/setacvalueindex $script:schemeGuid SUB_SLEEP STANDBYIDLE 0" }).Count | Should -Be 1
            @($script:powerCalls | Where-Object { $_ -like '/setacvalueindex*LIDACTION*' }).Count | Should -Be 0
            @($script:powerCalls | Where-Object { $_ -eq "/setactive $script:schemeGuid" }).Count | Should -Be 1
            @($warnings | Where-Object { $_ -match 'LIDACTION is not exposed' }).Count | Should -Be 1
        }

        It 'Undo skips a null lid value for legacy state without schemeGuid' {
            Undo-HrPowerStep -Prior @{ standbyAc=600; lidAc=$null }
            @($script:powerCalls | Where-Object { $_ -eq '/setacvalueindex SCHEME_CURRENT SUB_SLEEP STANDBYIDLE 600' }).Count | Should -Be 1
            @($script:powerCalls | Where-Object { $_ -like '/setacvalueindex*LIDACTION*' }).Count | Should -Be 0
            @($script:powerCalls | Where-Object { $_ -eq '/setactive SCHEME_CURRENT' }).Count | Should -Be 1
        }

        It 'Undo restores against saved schemeGuid and only activates it if still active' {
            $otherGuid = '8c5e7fda-e8bf-4a96-9a85-a6e23a8c635c'
            Undo-HrPowerStep -Prior @{ schemeGuid=$script:schemeGuid; standbyAc=600; lidAc=1 }
            @($script:powerCalls | Where-Object { $_ -eq "/setacvalueindex $script:schemeGuid SUB_SLEEP STANDBYIDLE 600" }).Count | Should -Be 1
            @($script:powerCalls | Where-Object { $_ -eq "/setacvalueindex $script:schemeGuid SUB_BUTTONS LIDACTION 1" }).Count | Should -Be 1
            @($script:powerCalls | Where-Object { $_ -eq "/setactive $script:schemeGuid" }).Count | Should -Be 1

            $script:powerCalls = @()
            Undo-HrPowerStep -Prior @{ schemeGuid=$otherGuid; standbyAc=900; lidAc=0 }
            @($script:powerCalls | Where-Object { $_ -eq "/setacvalueindex $otherGuid SUB_SLEEP STANDBYIDLE 900" }).Count | Should -Be 1
            @($script:powerCalls | Where-Object { $_ -like '/setactive*' }).Count | Should -Be 0
        }
    }
}
