$modulePath = Resolve-Path (Join-Path $PSScriptRoot '..\..\src\HopRelay\HopRelay.psd1')
Import-Module $modulePath -Force

InModuleScope HopRelay {
    Describe 'Install-HopRelayGateway orchestration' {
        BeforeEach {
            $script:statePath = Join-Path $TestDrive 'state.json'
            New-Item -ItemType Directory -Path $TestDrive -Force | Out-Null
            Remove-Item -LiteralPath $script:statePath -Force -ErrorAction SilentlyContinue
            $script:key = 'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIEexamplekeymaterial= client'
            $script:order = @()
            Mock Get-HrStatePath { $script:statePath }
            Mock Test-HrIsAdministrator { $true }
            Mock Get-HrSshdService { [pscustomobject]@{ StartType='Manual'; Status='Stopped' } }
            Mock Test-HrSshdStep { $false }
            Mock Test-HrFirewallStep { $false }
            Mock Test-HrAuthorizedKeyStep { $false }
            Mock Test-HrPowerStep { $false }
            Mock Set-HrSshdStep { $script:order += 'Sshd'; @{ startType='Manual'; status='Stopped' } }
            Mock Set-HrFirewallStep { $script:order += 'Firewall'; @{ builtInWasEnabled=$true } }
            Mock Set-HrAuthorizedKeyStep { param($Context) $script:order += 'AuthorizedKey'; @{ fileExisted=$false; sddl=$null; publicKey=$Context.PublicKey } }
            Mock Set-HrPowerStep { $script:order += 'Power'; @{ standbyAc=600; lidAc=1 } }
        }

        It 'applies each step once in order and saves priors in order' {
            $result = @(Install-HopRelayGateway -AllowedClientAddress 192.0.2.20 -PublicKey $script:key -KeepAwake)
            $script:order | Should -Be @('Sshd','Firewall','AuthorizedKey','Power')
            $result.Status | Should -Be @('Applied','Applied','Applied','Applied')
            $state = Get-Content -LiteralPath $script:statePath -Raw | ConvertFrom-Json
            @($state.steps).Count | Should -Be 4
            @($state.steps).name | Should -Be @('Sshd','Firewall','AuthorizedKey','Power')
            $state.steps[0].prior.startType | Should -Be 'Manual'
            $state.steps[1].prior.builtInWasEnabled | Should -BeTrue
            $state.steps[2].prior.publicKey | Should -Be $script:key
            $state.steps[3].prior.standbyAc | Should -Be 600
        }

        It 'does not set or write state when every step is already compliant' {
            Mock Test-HrSshdStep { $true }
            Mock Test-HrFirewallStep { $true }
            Mock Test-HrAuthorizedKeyStep { $true }
            $result = @(Install-HopRelayGateway -AllowedClientAddress 192.0.2.20 -PublicKey $script:key)
            $result.Status | Should -Be @('AlreadyCompliant','AlreadyCompliant','AlreadyCompliant')
            Test-Path -LiteralPath $script:statePath | Should -BeFalse
            Should -Not -Invoke Set-HrSshdStep
            Should -Not -Invoke Set-HrFirewallStep
            Should -Not -Invoke Set-HrAuthorizedKeyStep
        }

        It 'uses WouldApply and writes no state with WhatIf' {
            $result = @(Install-HopRelayGateway -AllowedClientAddress 192.0.2.20 -PublicKey $script:key -WhatIf)
            $result.Status | Should -Be @('WouldApply','WouldApply','WouldApply')
            Test-Path -LiteralPath $script:statePath | Should -BeFalse
            Should -Not -Invoke Set-HrFirewallStep
        }

        It 'throws for a non-administrator before setting anything' {
            Mock Test-HrIsAdministrator { $false }
            { Install-HopRelayGateway -AllowedClientAddress 192.0.2.20 -PublicKey $script:key } | Should -Throw '*elevated*'
            Should -Not -Invoke Set-HrSshdStep
        }

        It 'throws before any Set when sshd is missing' {
            Mock Get-HrSshdService { $null }
            { Install-HopRelayGateway -AllowedClientAddress 192.0.2.20 -PublicKey $script:key } | Should -Throw '*OpenSSH Server first*'
            Should -Not -Invoke Set-HrSshdStep
        }

        It 'does not evaluate the Power step without KeepAwake' {
            Install-HopRelayGateway -AllowedClientAddress 192.0.2.20 -PublicKey $script:key | Out-Null
            Should -Not -Invoke Test-HrPowerStep
            Should -Not -Invoke Set-HrPowerStep
        }

        It 'reruns a drifted step while preserving the original prior' {
            $original = @{ schemaVersion=1; steps=@(@{ name='Firewall'; prior=@{ builtInWasEnabled=$false; marker='original' } }) }
            ($original | ConvertTo-Json -Depth 10) | Set-Content -LiteralPath $script:statePath -Encoding utf8
            Mock Test-HrSshdStep { $true }
            Mock Test-HrAuthorizedKeyStep { $true }
            Mock Set-HrFirewallStep { @{ builtInWasEnabled=$true; marker='replacement' } }
            Install-HopRelayGateway -AllowedClientAddress 192.0.2.20 -PublicKey $script:key | Out-Null
            Should -Invoke Set-HrFirewallStep -Times 1
            $state = Get-Content -LiteralPath $script:statePath -Raw | ConvertFrom-Json
            @($state.steps).Count | Should -Be 1
            $state.steps[0].prior.marker | Should -Be 'original'
        }

        It 'rejects an invalid public key before system checks' {
            { Install-HopRelayGateway -AllowedClientAddress 192.0.2.20 -PublicKey 'not-a-key' } | Should -Throw '*PublicKey*'
            Should -Not -Invoke Get-HrSshdService
        }

        It 'rejects an invalid client address before system checks' {
            { Install-HopRelayGateway -AllowedClientAddress 'not-an-address' -PublicKey $script:key } | Should -Throw '*not a valid IPv4*'
            Should -Not -Invoke Get-HrSshdService
        }

        It 'handles UnauthorizedAccessException during WhatIf on AuthorizedKey with a warning and WouldApply' {
            Mock Test-HrIsAdministrator { $false }
            Mock Test-HrSshdStep { $true }
            Mock Test-HrFirewallStep { $true }
            Mock Test-HrAuthorizedKeyStep { throw (New-Object System.UnauthorizedAccessException 'Access denied') }

            $warnings = $null
            $result = @(Install-HopRelayGateway -AllowedClientAddress 192.0.2.20 -PublicKey $script:key -WhatIf -WarningVariable warnings)
            $result[2].Step | Should -Be 'AuthorizedKey'
            $result[2].Status | Should -Be 'WouldApply'
            @($warnings | Where-Object { $_ -match 'administrators_authorized_keys' }).Count | Should -Be 1
        }

        It 'warns for non-default SshPort missing from sshd_config even when Sshd is AlreadyCompliant' {
            Mock Test-HrSshdStep { $true }
            Mock Test-HrFirewallStep { $true }
            Mock Test-HrAuthorizedKeyStep { $true }
            Mock Get-HrSshdConfigContent { @('#Port 22') }

            $warnings = $null
            $result = @(Install-HopRelayGateway -AllowedClientAddress 192.0.2.20 -PublicKey $script:key -SshPort 2222 -WarningVariable warnings)
            $result[0].Status | Should -Be 'AlreadyCompliant'
            @($warnings | Where-Object { $_ -match 'Port 2222' }).Count | Should -Be 1
        }
    }

    Describe 'Install and Uninstall AuthorizedKey rotation' {
        BeforeEach {
            $script:statePath = Join-Path $TestDrive 'rotation-state.json'
            $script:keyPath = Join-Path $TestDrive 'rotated_authorized_keys'
            New-Item -ItemType Directory -Path $TestDrive -Force | Out-Null
            Remove-Item -LiteralPath $script:statePath -Force -ErrorAction SilentlyContinue
            Remove-Item -LiteralPath $script:keyPath -Force -ErrorAction SilentlyContinue
            Mock Get-HrStatePath { $script:statePath }
            Mock Test-HrIsAdministrator { $true }
            Mock Get-HrSshdService { [pscustomobject]@{ StartType='Automatic'; Status='Running' } }
            Mock Test-HrSshdStep { $true }
            Mock Test-HrFirewallStep { $true }
            Mock Get-HrAdministratorsAuthorizedKeysPath { $script:keyPath }
            Mock Get-HrFileSddl { 'ORIG-SDDL' }
            $script:restoredSddl = $null
            Mock Set-HrFileSddl { param($Path,$Sddl) $script:restoredSddl = $Sddl }
            Mock Set-HrAdminOnlyAcl { }
            Mock Test-HrAdminOnlyAcl { $true }
        }

        It 'merges rotated keys into addedKeys while preserving baseline and removes all rotated keys on uninstall' {
            $keyA = 'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIEkeyAexample= clientA'
            $keyB = 'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIEkeyBexample= clientB'
            [IO.File]::WriteAllText($script:keyPath, "ssh-rsa AAAA preexisting`r`n", (New-Object Text.UTF8Encoding $false))

            Install-HopRelayGateway -AllowedClientAddress 192.0.2.20 -PublicKey $keyA | Out-Null
            Mock Get-HrFileSddl { 'ADMIN-ONLY-SDDL' }
            Install-HopRelayGateway -AllowedClientAddress 192.0.2.20 -PublicKey $keyB | Out-Null

            $state = Get-Content -LiteralPath $script:statePath -Raw | ConvertFrom-Json
            $authPrior = $state.steps[0].prior
            $authPrior.fileExisted | Should -BeTrue
            $authPrior.sddl | Should -Be 'ORIG-SDDL'
            @($authPrior.addedKeys) | Should -Be @($keyA, $keyB)

            Uninstall-HopRelayGateway | Out-Null
            [IO.File]::ReadAllText($script:keyPath) | Should -Be "ssh-rsa AAAA preexisting`r`n"
            $script:restoredSddl | Should -Be 'ORIG-SDDL'
            Test-Path -LiteralPath $script:statePath | Should -BeFalse
        }
    }
}
