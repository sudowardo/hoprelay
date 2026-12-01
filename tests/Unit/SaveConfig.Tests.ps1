$modulePath = Resolve-Path (Join-Path $PSScriptRoot '..\..\src\HopRelay\HopRelay.psd1')
Import-Module $modulePath -Force

InModuleScope HopRelay {
    Describe 'Save-HrConfig' {
        BeforeEach {
            $script:testRoot = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
            New-Item -ItemType Directory -Path $script:testRoot -Force | Out-Null
            $script:configPath = Join-Path $script:testRoot 'config.json'
            $script:outDir = Join-Path $script:testRoot 'hoprelay.d'
        }

        It 'removes stale generated includes after a gateway rename but preserves foreign conf files' {
            $gateway = [ordered]@{
                name = 'old-gw'
                host = 'gateway.example.com'
                port = 22
                user = 'EXAMPLE\alice'
                identityFile = (Join-Path $script:testRoot 'id_ed25519')
            }
            $configObject = [ordered]@{ schemaVersion = 1; gateways = @($gateway) }
            Save-HrConfig -ConfigObject $configObject -ConfigPath $script:configPath -OutputDirectory $script:outDir | Out-Null
            $oldPath = Join-Path $script:outDir 'old-gw.conf'
            Test-Path -LiteralPath $oldPath -PathType Leaf | Should -BeTrue
            $foreignPath = Join-Path $script:outDir 'foreign.conf'
            Write-HrUtf8NoBomFile -Path $foreignPath -Content "# handwritten`nHost foreign`n"

            $gateway['name'] = 'new-gw'
            $result = Save-HrConfig -ConfigObject $configObject -ConfigPath $script:configPath -OutputDirectory $script:outDir

            Test-Path -LiteralPath $oldPath | Should -BeFalse
            Test-Path -LiteralPath (Join-Path $script:outDir 'new-gw.conf') -PathType Leaf | Should -BeTrue
            Test-Path -LiteralPath $foreignPath -PathType Leaf | Should -BeTrue
            $result.ConfigPath | Should -Be $script:configPath
            @($result.GeneratedFiles) | Should -Contain (Join-Path $script:outDir 'new-gw.conf')
        }

        It 'keeps a target localPort through a save and reload' {
            $target = [ordered]@{ name = 'bastion'; host = 'bastion.example.com'; port = 22; localPort = 2222 }
            $gateway = [ordered]@{
                name = 'lab-gw'
                host = 'gateway.example.com'
                port = 22
                user = 'EXAMPLE\alice'
                identityFile = (Join-Path $script:testRoot 'id_ed25519')
                targets = @($target)
            }
            # Saved from the shape the bridge hands over: parsed request JSON, not a hashtable.
            $configObject = ([ordered]@{ schemaVersion = 1; gateways = @($gateway) } | ConvertTo-Json -Depth 10) | ConvertFrom-Json
            Save-HrConfig -ConfigObject $configObject -ConfigPath $script:configPath -OutputDirectory $script:outDir | Out-Null

            $loaded = @(Import-HrConfig -Path $script:configPath)[0]
            $loaded.targets[0].localPort | Should -Be 2222
            ($loaded.targets[0].localPort -is [int]) | Should -BeTrue
            [IO.File]::ReadAllText((Join-Path $script:outDir 'lab-gw.conf')) | Should -Not -Match '2222'
        }

        It 'leaves an existing config byte-identical and removes tmp when validation fails' {
            $gateway = [ordered]@{
                name = 'lab-gw'
                host = 'gateway.example.com'
                port = 22
                user = 'EXAMPLE\alice'
                identityFile = (Join-Path $script:testRoot 'id_ed25519')
            }
            $validObject = [ordered]@{ schemaVersion = 1; gateways = @($gateway) }
            Save-HrConfig -ConfigObject $validObject -ConfigPath $script:configPath -OutputDirectory $script:outDir | Out-Null
            $before = [Convert]::ToBase64String([IO.File]::ReadAllBytes($script:configPath))
            $invalidGateway = [ordered]@{ name = 'lab-gw'; host = 'gateway.example.com'; port = 22; identityFile = 'x' }
            $invalidObject = [ordered]@{ schemaVersion = 1; gateways = @($invalidGateway) }

            { Save-HrConfig -ConfigObject $invalidObject -ConfigPath $script:configPath -OutputDirectory $script:outDir } | Should -Throw '*failed validation*'

            [Convert]::ToBase64String([IO.File]::ReadAllBytes($script:configPath)) | Should -Be $before
            Test-Path -LiteralPath "$script:configPath.tmp" | Should -BeFalse
        }
    }
}
