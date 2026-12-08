$modulePath = Resolve-Path (Join-Path $PSScriptRoot '..\..\src\HopRelay\HopRelay.psd1')
Import-Module $modulePath -Force

InModuleScope HopRelay {
    Describe 'Initialize-HopRelayConfig' {
        BeforeEach {
            $script:testRoot = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
            New-Item -ItemType Directory -Path $script:testRoot -Force | Out-Null
            $script:answers = @{}
            $script:answerIndexes = @{}
            $script:asked = @()
            $script:keygenCalls = @()
            Mock Read-HrPrompt {
                param($Id, $Message, $Default, $Pattern, $PatternHint, $Required)
                $script:asked += $Id
                $index = 0
                if ($script:answerIndexes.ContainsKey($Id)) { $index = $script:answerIndexes[$Id] }
                if (-not $script:answers.ContainsKey($Id) -or $index -ge $script:answers[$Id].Count) {
                    throw "Unexpected prompt '$Id'."
                }
                $script:answerIndexes[$Id] = $index + 1
                return $script:answers[$Id][$index]
            }
            Mock Invoke-HrSshKeygen {
                param($Path)
                $script:keygenCalls += $Path
            }
        }

        It 'writes and exports a complete gateway config from wizard answers' {
            $configPath = Join-Path $script:testRoot 'config.json'
            $outDir = Join-Path $script:testRoot 'hoprelay.d'
            $identity = Join-Path $script:testRoot 'id_ed25519'
            New-Item -ItemType File -Path $identity -Force | Out-Null
            $script:answers['gatewayName'] = @('lab-gw')
            $script:answers['gatewayHost'] = @('192.0.2.11')
            $script:answers['gatewayUser'] = @('EXAMPLE\alice')
            $script:answers['identityFile'] = @($identity)
            $script:answers['socksPort'] = @('1080')
            $script:answers['vpnAdapterPattern'] = @('Fortinet*')
            $script:answers['targetName'] = @('bastion','')
            $script:answers['targetHost'] = @('bastion.example.com')
            $script:answers['targetUser'] = @('ubuntu')
            $script:answers['targetPort'] = @('22')

            $result = Initialize-HopRelayConfig -ConfigPath $configPath -OutputDirectory $outDir

            $gateways = @(Import-HrConfig -Path $configPath)
            $gateways.Count | Should -Be 1
            $gateway = $gateways[0]
            $gateway.name | Should -Be 'lab-gw'
            $gateway.host | Should -Be '192.0.2.11'
            $gateway.user | Should -Be 'EXAMPLE\alice'
            $gateway.identityFile | Should -Be $identity
            $gateway.socksPort | Should -Be 1080
            ($gateway.socksPort -is [int]) | Should -BeTrue
            $gateway.vpnAdapterPattern | Should -Be 'Fortinet*'
            @($gateway.targets).Count | Should -Be 1
            $gateway.targets[0].name | Should -Be 'bastion'
            $gateway.targets[0].host | Should -Be 'bastion.example.com'
            $gateway.targets[0].user | Should -Be 'ubuntu'
            $gateway.targets[0].port | Should -Be 22
            ($gateway.targets[0].port -is [int]) | Should -BeTrue
            $sshConfigPath = Join-Path $outDir 'lab-gw.conf'
            Test-Path -LiteralPath $sshConfigPath -PathType Leaf | Should -BeTrue
            Get-Content -LiteralPath $sshConfigPath -Raw | Should -Match 'ProxyJump lab-gw'
            $result.PublicKeyPath | Should -Be "$identity.pub"
            Should -Not -Invoke Invoke-HrSshKeygen
            $script:asked | Should -Not -Contain 'generateKey'
        }

        It 'omits socks and vpn settings and writes no targets when skipped' {
            $configPath = Join-Path $script:testRoot 'config.json'
            $outDir = Join-Path $script:testRoot 'hoprelay.d'
            $identity = Join-Path $script:testRoot 'id_ed25519'
            New-Item -ItemType File -Path $identity -Force | Out-Null
            $script:answers['gatewayName'] = @('lab-gw')
            $script:answers['gatewayHost'] = @('gateway.example.com')
            $script:answers['gatewayUser'] = @('EXAMPLE\alice')
            $script:answers['identityFile'] = @($identity)
            $script:answers['socksPort'] = @('none')
            $script:answers['vpnAdapterPattern'] = @('')
            $script:answers['targetName'] = @('')

            Initialize-HopRelayConfig -ConfigPath $configPath -OutputDirectory $outDir | Out-Null

            $gateway = @(Import-HrConfig -Path $configPath)[0]
            ($null -eq $gateway.socksPort) | Should -BeTrue
            ($null -eq $gateway.vpnAdapterPattern) | Should -BeTrue
            @($gateway.targets).Count | Should -Be 0
        }

        It 'refuses to overwrite an existing config without Force and overwrites it with Force' {
            $configPath = Join-Path $script:testRoot 'config.json'
            $outDir = Join-Path $script:testRoot 'hoprelay.d'
            [IO.File]::WriteAllBytes($configPath, [Text.Encoding]::UTF8.GetBytes("existing config`r`n"))
            $before = [Convert]::ToBase64String([IO.File]::ReadAllBytes($configPath))

            { Initialize-HopRelayConfig -ConfigPath $configPath -OutputDirectory $outDir } | Should -Throw '*already exists*'
            [Convert]::ToBase64String([IO.File]::ReadAllBytes($configPath)) | Should -Be $before
            Should -Not -Invoke Read-HrPrompt

            $identity = Join-Path $script:testRoot 'id_ed25519'
            New-Item -ItemType File -Path $identity -Force | Out-Null
            $script:answers['gatewayName'] = @('lab-gw')
            $script:answers['gatewayHost'] = @('192.0.2.11')
            $script:answers['gatewayUser'] = @('EXAMPLE\alice')
            $script:answers['identityFile'] = @($identity)
            $script:answers['socksPort'] = @('none')
            $script:answers['vpnAdapterPattern'] = @('')
            $script:answers['targetName'] = @('')

            Initialize-HopRelayConfig -ConfigPath $configPath -OutputDirectory $outDir -Force | Out-Null
            [Convert]::ToBase64String([IO.File]::ReadAllBytes($configPath)) | Should -Not -Be $before
            @(Import-HrConfig -Path $configPath).Count | Should -Be 1
        }

        It 'generates the key once when the key is missing and the user answers yes' {
            $configPath = Join-Path $script:testRoot 'config.json'
            $outDir = Join-Path $script:testRoot 'hoprelay.d'
            $identity = Join-Path $script:testRoot 'missing_ed25519'
            $script:answers['gatewayName'] = @('lab-gw')
            $script:answers['gatewayHost'] = @('192.0.2.11')
            $script:answers['gatewayUser'] = @('EXAMPLE\alice')
            $script:answers['identityFile'] = @($identity)
            $script:answers['generateKey'] = @('y')
            $script:answers['socksPort'] = @('none')
            $script:answers['vpnAdapterPattern'] = @('')
            $script:answers['targetName'] = @('')

            Initialize-HopRelayConfig -ConfigPath $configPath -OutputDirectory $outDir | Out-Null

            $script:keygenCalls.Count | Should -Be 1
            $script:keygenCalls[0] | Should -Be $identity
        }

        It 'does not generate the key when the user answers no but still writes the config' {
            $configPath = Join-Path $script:testRoot 'config.json'
            $outDir = Join-Path $script:testRoot 'hoprelay.d'
            $identity = Join-Path $script:testRoot 'missing_ed25519'
            $script:answers['gatewayName'] = @('lab-gw')
            $script:answers['gatewayHost'] = @('192.0.2.11')
            $script:answers['gatewayUser'] = @('EXAMPLE\alice')
            $script:answers['identityFile'] = @($identity)
            $script:answers['generateKey'] = @('n')
            $script:answers['socksPort'] = @('none')
            $script:answers['vpnAdapterPattern'] = @('')
            $script:answers['targetName'] = @('')

            Initialize-HopRelayConfig -ConfigPath $configPath -OutputDirectory $outDir | Out-Null

            Should -Not -Invoke Invoke-HrSshKeygen
            Test-Path -LiteralPath $configPath -PathType Leaf | Should -BeTrue
        }

        It 'writes nothing under WhatIf even when key generation is accepted' {
            $configPath = Join-Path $script:testRoot 'config.json'
            $tmpPath = "$configPath.tmp"
            $outDir = Join-Path $script:testRoot 'hoprelay.d'
            $identity = Join-Path $script:testRoot 'missing_ed25519'
            $script:answers['gatewayName'] = @('lab-gw')
            $script:answers['gatewayHost'] = @('192.0.2.11')
            $script:answers['gatewayUser'] = @('EXAMPLE\alice')
            $script:answers['identityFile'] = @($identity)
            $script:answers['generateKey'] = @('y')
            $script:answers['socksPort'] = @('none')
            $script:answers['vpnAdapterPattern'] = @('')
            $script:answers['targetName'] = @('')

            Initialize-HopRelayConfig -ConfigPath $configPath -OutputDirectory $outDir -WhatIf | Out-Null

            Test-Path -LiteralPath $configPath | Should -BeFalse
            Test-Path -LiteralPath $tmpPath | Should -BeFalse
            Test-Path -LiteralPath $outDir | Should -BeFalse
            Should -Not -Invoke Invoke-HrSshKeygen
        }

        It 'accepts case-insensitive NONE for socksPort' {
            $configPath = Join-Path $script:testRoot 'config.json'
            $outDir = Join-Path $script:testRoot 'hoprelay.d'
            $identity = Join-Path $script:testRoot 'id_ed25519'
            New-Item -ItemType File -Path $identity -Force | Out-Null
            $script:answers['gatewayName'] = @('lab-gw')
            $script:answers['gatewayHost'] = @('192.0.2.11')
            $script:answers['gatewayUser'] = @('EXAMPLE\alice')
            $script:answers['identityFile'] = @($identity)
            $script:answers['socksPort'] = @('NONE')
            $script:answers['vpnAdapterPattern'] = @('')
            $script:answers['targetName'] = @('')

            Initialize-HopRelayConfig -ConfigPath $configPath -OutputDirectory $outDir | Out-Null

            $gateway = @(Import-HrConfig -Path $configPath)[0]
            ($null -eq $gateway.socksPort) | Should -BeTrue
        }

        It 'honors GatewayPort parameter in config and exported SSH config' {
            $configPath = Join-Path $script:testRoot 'config.json'
            $outDir = Join-Path $script:testRoot 'hoprelay.d'
            $identity = Join-Path $script:testRoot 'id_ed25519'
            New-Item -ItemType File -Path $identity -Force | Out-Null
            $script:answers['gatewayName'] = @('lab-gw')
            $script:answers['gatewayHost'] = @('192.0.2.11')
            $script:answers['gatewayUser'] = @('EXAMPLE\alice')
            $script:answers['identityFile'] = @($identity)
            $script:answers['socksPort'] = @('none')
            $script:answers['vpnAdapterPattern'] = @('')
            $script:answers['targetName'] = @('')

            Initialize-HopRelayConfig -ConfigPath $configPath -OutputDirectory $outDir -GatewayPort 2222 | Out-Null

            $gateway = @(Import-HrConfig -Path $configPath)[0]
            $gateway.port | Should -Be 2222
            Get-Content -LiteralPath (Join-Path $outDir 'lab-gw.conf') -Raw | Should -Match 'Port 2222'
        }

        It 'cleans up temporary file and preserves existing config when generated config fails validation' {
            $configPath = Join-Path $script:testRoot 'config.json'
            $tmpPath = "$configPath.tmp"
            $outDir = Join-Path $script:testRoot 'hoprelay.d'
            $identity = Join-Path $script:testRoot 'id_ed25519'
            New-Item -ItemType File -Path $identity -Force | Out-Null
            [IO.File]::WriteAllText($configPath, '{"existing":true}')
            $before = [IO.File]::ReadAllText($configPath)

            # Force an invalid gateway host past the mocked prompt to exercise atomic validation failure handling.
            $script:answers['gatewayName'] = @('lab-gw')
            $script:answers['gatewayHost'] = @('-invalid-host')
            $script:answers['gatewayUser'] = @('EXAMPLE\alice')
            $script:answers['identityFile'] = @($identity)
            $script:answers['socksPort'] = @('none')
            $script:answers['vpnAdapterPattern'] = @('')
            $script:answers['targetName'] = @('')

            { Initialize-HopRelayConfig -ConfigPath $configPath -OutputDirectory $outDir -Force } | Should -Throw '*failed validation*'

            Test-Path -LiteralPath $tmpPath | Should -BeFalse
            [IO.File]::ReadAllText($configPath) | Should -BeExactly $before
        }
    }

    Describe 'Initialize-HopRelayConfig inline prompt validation' {
        It 're-prompts inline for invalid host, socksPort, and colliding target aliases' {
            $testRoot = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
            New-Item -ItemType Directory -Path $testRoot -Force | Out-Null
            $configPath = Join-Path $testRoot 'config.json'
            $outDir = Join-Path $testRoot 'hoprelay.d'
            $identity = Join-Path $testRoot 'id_ed25519'
            New-Item -ItemType File -Path $identity -Force | Out-Null

            $script:readHostQueue = New-Object 'System.Collections.Generic.Queue[string]'
            foreach ($item in @(
                'lab-gw',           # gatewayName
                '-oBadOption',      # gatewayHost (rejected: leading '-')
                '192.0.2.11',       # gatewayHost (valid)
                'EXAMPLE\alice',    # gatewayUser
                $identity,          # identityFile
                '80',               # socksPort (rejected: below 1024)
                '1080',             # socksPort (valid)
                '',                 # vpnAdapterPattern (skipped)
                'lab-gw-socks',     # targetName (rejected: collides with socks alias)
                'bastion',          # targetName (valid)
                'bastion.example.com', # targetHost
                '',                 # targetUser (skipped)
                '22',               # targetPort
                'bastion',          # targetName (rejected: duplicate target alias)
                ''                  # targetName (done)
            )) {
                $script:readHostQueue.Enqueue($item)
            }
            Mock Read-Host { $script:readHostQueue.Dequeue() }
            Mock Invoke-HrSshKeygen {}

            Initialize-HopRelayConfig -ConfigPath $configPath -OutputDirectory $outDir 3>$null | Out-Null

            $script:readHostQueue.Count | Should -Be 0
            $gateway = @(Import-HrConfig -Path $configPath)[0]
            $gateway.host | Should -Be '192.0.2.11'
            $gateway.socksPort | Should -Be 1080
            @($gateway.targets).Count | Should -Be 1
            $gateway.targets[0].name | Should -Be 'bastion'
        }
    }

    Describe 'Read-HrPrompt' {
        It 'repeats until a required answer matches the pattern' {
            $script:readHostAnswers = New-Object 'System.Collections.Generic.Queue[string]'
            $script:readHostAnswers.Enqueue('')
            $script:readHostAnswers.Enqueue('Bad Name')
            $script:readHostAnswers.Enqueue('ok-name')
            Mock Read-Host { $script:readHostAnswers.Dequeue() }

            $result = Read-HrPrompt -Id 'test' -Message 'Name' -Pattern '^[a-z0-9-]+$' -Required

            $result | Should -Be 'ok-name'
            Should -Invoke Read-Host -Times 3
        }

        It 'repeats until a Validate scriptblock returns true' {
            $script:readHostAnswers = New-Object 'System.Collections.Generic.Queue[string]'
            $script:readHostAnswers.Enqueue('-bad')
            $script:readHostAnswers.Enqueue('192.0.2.11')
            Mock Read-Host { $script:readHostAnswers.Dequeue() }

            $result = Read-HrPrompt -Id 'test' -Message 'Host' -Validate { param($v) Test-HrHostValue -Value $v } -PatternHint 'Invalid host.' -Required 3>$null

            $result | Should -Be '192.0.2.11'
            Should -Invoke Read-Host -Times 2
        }

        It 'returns the default for blank input' {
            Mock Read-Host { '' }

            $result = Read-HrPrompt -Id 'test' -Message 'Name' -Default 'gateway'

            $result | Should -Be 'gateway'
        }
    }
}
