$modulePath = Resolve-Path (Join-Path $PSScriptRoot '..\..\src\HopRelay\HopRelay.psd1')
Import-Module $modulePath -Force

InModuleScope HopRelay {
    Describe 'Stop-HopRelayGateway' {
        BeforeEach {
            $script:testRoot = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
            New-Item -ItemType Directory -Path $script:testRoot -Force | Out-Null
            $script:configPath = Join-Path $script:testRoot 'config.json'
            $identity = Join-Path $script:testRoot 'id_ed25519'
            $gateways = @(
                [ordered]@{ name='lab-gw'; host='192.0.2.11'; port=22; user='EXAMPLE\alice'; identityFile=$identity }
                [ordered]@{ name='home-gw'; host='192.0.2.12'; port=2222; user='EXAMPLE\alice'; identityFile=$identity }
            )
            Write-HrUtf8NoBomFile -Path $script:configPath -Content ([ordered]@{ schemaVersion=1; gateways=$gateways } | ConvertTo-Json -Depth 10)
            $script:sshResult = [pscustomobject]@{ ExitCode=0; StdOut=''; StdErr='' }
            $script:sshCalls = @()
            Mock Invoke-HrSsh {
                param($Gateway, $RemoteCommand)
                $script:sshCalls += @{ Gateway=$Gateway; RemoteCommand=$RemoteCommand }
                return $script:sshResult
            }
        }

        It 'does not invoke ssh with WhatIf' {
            $result = Stop-HopRelayGateway -ConfigPath $script:configPath -Gateway 'lab-gw' -WhatIf
            Should -Not -Invoke Invoke-HrSsh
            $result.Gateway | Should -Be 'lab-gw'
            $result.Requested | Should -BeFalse
        }

        It 'sends the delayed shutdown to the selected gateway only' {
            $result = Stop-HopRelayGateway -ConfigPath $script:configPath -Gateway 'home-gw' -Confirm:$false
            $result.Gateway | Should -Be 'home-gw'
            $result.Requested | Should -BeTrue
            $script:sshCalls.Count | Should -Be 1
            $script:sshCalls[0].Gateway.host | Should -Be '192.0.2.12'
            $script:sshCalls[0].RemoteCommand | Should -BeExactly 'shutdown /s /t 5'
        }

        It 'refuses to pick a gateway when several are configured and none is named' {
            { Stop-HopRelayGateway -ConfigPath $script:configPath -Confirm:$false } | Should -Throw '*specify -Gateway*'
            Should -Not -Invoke Invoke-HrSsh
        }

        It 'throws the trimmed ssh stderr when the remote command fails' {
            $script:sshResult = [pscustomobject]@{ ExitCode=255; StdOut=''; StdErr="  Host key verification failed.`r`n" }
            { Stop-HopRelayGateway -ConfigPath $script:configPath -Gateway 'lab-gw' -Confirm:$false } | Should -Throw 'Host key verification failed.'
        }

        It 'is exported by the module' {
            (Get-Module HopRelay).ExportedFunctions.Keys | Should -Contain 'Stop-HopRelayGateway'
        }
    }
}
