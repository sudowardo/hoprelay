$modulePath = Resolve-Path (Join-Path $PSScriptRoot '..\..\src\HopRelay\HopRelay.psd1')
Import-Module $modulePath -Force

InModuleScope HopRelay {
    Describe 'Uninstall-HopRelayGateway' {
        BeforeEach {
            $script:statePath = Join-Path $TestDrive 'state.json'
            New-Item -ItemType Directory -Path $TestDrive -Force | Out-Null
            $script:undoOrder = @()
            $script:undoTypes = @()
            Mock Get-HrStatePath { $script:statePath }
            Mock Test-HrIsAdministrator { $true }
            Mock Undo-HrSshdStep { $script:undoOrder += 'Sshd'; $script:undoTypes += $Prior.GetType().Name }
            Mock Undo-HrFirewallStep { $script:undoOrder += 'Firewall'; $script:undoTypes += $Prior.GetType().Name }
            Mock Undo-HrAuthorizedKeyStep { $script:undoOrder += 'AuthorizedKey'; $script:undoTypes += $Prior.GetType().Name }
        }

        It 'calls Undo in reverse order with priors converted to hashtables and removes state' {
            $state = @{ schemaVersion=1; steps=@(
                @{ name='Sshd'; prior=@{ startType='Manual'; status='Stopped' } },
                @{ name='Firewall'; prior=@{ builtInWasEnabled=$true } },
                @{ name='AuthorizedKey'; prior=@{ fileExisted=$false; publicKey='ssh-ed25519 AAAA=' } }
            ) }
            ($state | ConvertTo-Json -Depth 10) | Set-Content -LiteralPath $script:statePath -Encoding utf8
            $result = @(Uninstall-HopRelayGateway)
            $script:undoOrder | Should -Be @('AuthorizedKey','Firewall','Sshd')
            $script:undoTypes | Should -Be @('Hashtable','Hashtable','Hashtable')
            $result.Status | Should -Be @('Reverted','Reverted','Reverted')
            Test-Path -LiteralPath $script:statePath | Should -BeFalse
        }

        It 'throws when no state file exists' {
            { Uninstall-HopRelayGateway } | Should -Throw '*Nothing to uninstall*'
        }

        It 'does not undo or delete state with WhatIf' {
            $state = @{ schemaVersion=1; steps=@(@{ name='Sshd'; prior=@{ startType='Manual'; status='Stopped' } }) }
            ($state | ConvertTo-Json -Depth 10) | Set-Content -LiteralPath $script:statePath -Encoding utf8
            $result = @(Uninstall-HopRelayGateway -WhatIf)
            $result[0].Status | Should -Be 'WouldRevert'
            Test-Path -LiteralPath $script:statePath | Should -BeTrue
            Should -Not -Invoke Undo-HrSshdStep
        }

        It 'rejects unknown step names in state.json before reverting any step' {
            $state = @{ schemaVersion=1; steps=@(
                @{ name='BogusStep'; prior=@{} },
                @{ name='Sshd'; prior=@{ startType='Manual'; status='Stopped' } }
            ) }
            ($state | ConvertTo-Json -Depth 10) | Set-Content -LiteralPath $script:statePath -Encoding utf8
            { Uninstall-HopRelayGateway } | Should -Throw "*Unsupported HopRelay step 'BogusStep'*"
            Should -Not -Invoke Undo-HrSshdStep
            Test-Path -LiteralPath $script:statePath | Should -BeTrue
        }

        It 'updates state.json progressively so a mid-uninstall failure preserves only un-reverted steps' {
            $state = @{ schemaVersion=1; steps=@(
                @{ name='Sshd'; prior=@{ startType='Manual'; status='Stopped' } },
                @{ name='Firewall'; prior=@{ builtInWasEnabled=$true } },
                @{ name='AuthorizedKey'; prior=@{ fileExisted=$false; publicKey='ssh-ed25519 AAAA=' } }
            ) }
            ($state | ConvertTo-Json -Depth 10) | Set-Content -LiteralPath $script:statePath -Encoding utf8
            Mock Undo-HrFirewallStep { throw 'firewall removal failed' }

            { Uninstall-HopRelayGateway } | Should -Throw "*HopRelay undo step 'Firewall' failed*"
            $script:undoOrder | Should -Be @('AuthorizedKey')
            Test-Path -LiteralPath $script:statePath | Should -BeTrue
            $remaining = Get-Content -LiteralPath $script:statePath -Raw | ConvertFrom-Json
            @($remaining.steps).name | Should -Be @('Sshd','Firewall')
        }
    }
}
