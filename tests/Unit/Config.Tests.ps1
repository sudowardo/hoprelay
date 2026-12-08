$modulePath = Resolve-Path (Join-Path $PSScriptRoot '..\..\src\HopRelay\HopRelay.psd1')
Import-Module $modulePath -Force

BeforeAll {
    $global:HopRelayTestRoot = Resolve-Path (Join-Path $PSScriptRoot '..\..')
}

InModuleScope HopRelay {
    Describe 'Import-HrConfig' {
        BeforeAll {
            function Write-ConfigObject {
                param($Object)
                ($Object | ConvertTo-Json -Depth 10) | Set-Content -LiteralPath $script:configPath -Encoding utf8
            }
        }

        BeforeEach {
            $script:configPath = Join-Path $TestDrive 'config.json'
            New-Item -ItemType Directory -Path $TestDrive -Force | Out-Null
        }

        It 'loads the repository example and applies default port 22' {
            $example = Join-Path $global:HopRelayTestRoot 'config\hoprelay.example.json'
            $result = @(Import-HrConfig -Path $example)
            $result.Count | Should -Be 1
            $result[0].name | Should -Be 'lab-gw'
            $result[0].port | Should -Be 22
            $result[0].targets[0].port | Should -Be 22
            $result[0].targets[0].localPort | Should -Be 2222
        }

        It 'returns a valid target localPort as an integer and null when it is absent' {
            Write-ConfigObject @{ schemaVersion=1; gateways=@(@{ name='lab-gw'; host='192.0.2.11'; user='EXAMPLE\alice'; identityFile='~/.ssh/key'; targets=@(@{ name='with-port'; host='bastion.example.com'; localPort=2222 }, @{ name='without-port'; host='db.example.com' }) }) }
            $targets = @(Import-HrConfig -Path $script:configPath)[0].targets
            $withPort = $targets | Where-Object { $_.name -eq 'with-port' }
            $withoutPort = $targets | Where-Object { $_.name -eq 'without-port' }
            $withPort.localPort | Should -Be 2222
            ($withPort.localPort -is [int]) | Should -BeTrue
            (@($withoutPort.PSObject.Properties.Name) -contains 'localPort') | Should -BeTrue
            ($null -eq $withoutPort.localPort) | Should -BeTrue
        }

        It 'rejects a localPort that is <label>' -ForEach @(
            @{ label='below the range'; value=1023 }
            @{ label='above the range'; value=65536 }
            @{ label='a string'; value='2222' }
            @{ label='a fraction'; value=2222.5 }
            @{ label='a boolean'; value=$true }
        ) {
            Write-ConfigObject @{ schemaVersion=1; gateways=@(@{ name='lab-gw'; host='192.0.2.11'; user='EXAMPLE\alice'; identityFile='~/.ssh/key'; targets=@(@{ name='bastion'; host='bastion.example.com'; localPort=$value }) }) }
            { Import-HrConfig -Path $script:configPath } | Should -Throw "*Invalid localPort for target 'bastion'; expected an integer from 1024 through 65535.*"
        }

        It 'rejects a localPort shared by two targets of different gateways' {
            $first = @{ name='gw-a'; host='192.0.2.11'; user='EXAMPLE\alice'; identityFile='~/.ssh/key'; targets=@(@{ name='svc-a'; host='a.example.com'; localPort=2222 }) }
            $second = @{ name='gw-b'; host='192.0.2.12'; user='EXAMPLE\alice'; identityFile='~/.ssh/key'; targets=@(@{ name='svc-b'; host='b.example.com'; localPort=2222 }) }
            Write-ConfigObject @{ schemaVersion=1; gateways=@($first, $second) }
            { Import-HrConfig -Path $script:configPath } | Should -Throw '*Duplicate local port 2222.*'
        }

        It 'rejects a localPort equal to a socksPort declared on a later gateway' {
            $first = @{ name='gw-a'; host='192.0.2.11'; user='EXAMPLE\alice'; identityFile='~/.ssh/key'; targets=@(@{ name='svc-a'; host='a.example.com'; localPort=1080 }) }
            $second = @{ name='gw-b'; host='192.0.2.12'; user='EXAMPLE\alice'; identityFile='~/.ssh/key'; socksPort=1080 }
            Write-ConfigObject @{ schemaVersion=1; gateways=@($first, $second) }
            { Import-HrConfig -Path $script:configPath } | Should -Throw '*Duplicate local port 1080.*'
        }

        It 'rejects a missing gateway user' {
            Write-ConfigObject @{ schemaVersion=1; gateways=@(@{ name='lab-gw'; host='192.0.2.11'; identityFile='~/.ssh/key' }) }
            { Import-HrConfig -Path $script:configPath } | Should -Throw '*user*required*'
        }

        It 'rejects duplicate aliases including target collision with generated socks alias' {
            Write-ConfigObject @{ schemaVersion=1; gateways=@(@{ name='lab-gw'; host='192.0.2.11'; user='EXAMPLE\alice'; identityFile='~/.ssh/key'; socksPort=1080; targets=@(@{ name='lab-gw-socks'; host='bastion.example.com' }) }) }
            { Import-HrConfig -Path $script:configPath } | Should -Throw "*Duplicate Host alias 'lab-gw-socks'*"
        }

        It 'rejects unknown properties' {
            Write-ConfigObject @{ schemaVersion=1; gateways=@(@{ name='lab-gw'; host='192.0.2.11'; user='EXAMPLE\alice'; identityFile='~/.ssh/key'; sockPort=1080 }) }
            { Import-HrConfig -Path $script:configPath } | Should -Throw "*Unknown property 'sockPort'*"
        }

        It 'rejects uppercase gateway names and non-array gateways' {
            Write-ConfigObject @{ schemaVersion=1; gateways=@(@{ name='Lab-gw'; host='192.0.2.11'; user='EXAMPLE\alice'; identityFile='~/.ssh/key' }) }
            { Import-HrConfig -Path $script:configPath } | Should -Throw '*Invalid name*'
            Write-ConfigObject @{ schemaVersion=1; gateways=@{ name='lab-gw'; host='192.0.2.11'; user='EXAMPLE\alice'; identityFile='~/.ssh/key' } }
            { Import-HrConfig -Path $script:configPath } | Should -Throw '*gateways must be a non-empty array*'
        }

        It 'rejects numeric fields represented as JSON strings' {
            Write-ConfigObject @{ schemaVersion='1'; gateways=@(@{ name='lab-gw'; host='192.0.2.11'; user='EXAMPLE\alice'; identityFile='~/.ssh/key'; port='22' }) }
            try {
                Import-HrConfig -Path $script:configPath
                throw 'expected validation to fail'
            } catch {
                $_.Exception.Message | Should -Match 'schemaVersion must be 1'
                $_.Exception.Message | Should -Match 'Invalid port'
            }
        }

        It 'rejects unsupported schemaVersion' {
            Write-ConfigObject @{ schemaVersion=2; gateways=@(@{ name='lab-gw'; host='192.0.2.11'; user='EXAMPLE\alice'; identityFile='~/.ssh/key' }) }
            { Import-HrConfig -Path $script:configPath } | Should -Throw '*schemaVersion must be 1*'
        }

        It 'rejects host values containing whitespace or control characters' {
            Write-ConfigObject @{ schemaVersion=1; gateways=@(@{ name='lab-gw'; host="bad host"; user='EXAMPLE\alice'; identityFile='~/.ssh/key' }) }
            { Import-HrConfig -Path $script:configPath } | Should -Throw '*Invalid host*'
            Write-ConfigObject @{ schemaVersion=1; gateways=@(@{ name='lab-gw'; host="bad`nhost"; user='EXAMPLE\alice'; identityFile='~/.ssh/key' }) }
            { Import-HrConfig -Path $script:configPath } | Should -Throw '*Invalid host*'
        }

        It 'reports multiple violations in one error' {
            Write-ConfigObject @{ schemaVersion=2; gateways=@(@{ name='BAD NAME'; host='bad host'; identityFile='~/.ssh/key'; typo=1 }) }
            try {
                Import-HrConfig -Path $script:configPath
                throw 'expected validation to fail'
            } catch {
                $_.Exception.Message | Should -Match 'schemaVersion must be 1'
                $_.Exception.Message | Should -Match 'Invalid name'
                $_.Exception.Message | Should -Match 'Invalid host'
                $_.Exception.Message | Should -Match 'Invalid user'
                $_.Exception.Message | Should -Match "Unknown property 'typo'"
            }
        }

        It 'rejects non-object JSON roots such as null and arrays' {
            foreach ($raw in @('null', '[]', '[{"schemaVersion":1}]')) {
                [IO.File]::WriteAllText($script:configPath, $raw)
                { Import-HrConfig -Path $script:configPath } | Should -Throw '*Config root must be a JSON object*'
            }
        }

        It 'rejects non-object gateway and target entries' {
            [IO.File]::WriteAllText($script:configPath, '{"schemaVersion":1,"gateways":[123]}')
            { Import-HrConfig -Path $script:configPath } | Should -Throw '*gateway at index 0 must be a JSON object*'

            [IO.File]::WriteAllText($script:configPath, '{"schemaVersion":1,"gateways":[{"name":"lab-gw","host":"192.0.2.11","user":"EXAMPLE\\alice","identityFile":"~/.ssh/key","targets":[123]}]}')
            { Import-HrConfig -Path $script:configPath } | Should -Throw "*target at index 0 of gateway 'lab-gw' must be a JSON object*"
        }

        It 'rejects host and user values starting with a hyphen to prevent SSH option injection' {
            Write-ConfigObject @{ schemaVersion=1; gateways=@(@{ name='lab-gw'; host='-oProxyCommand=calc'; user='EXAMPLE\alice'; identityFile='~/.ssh/key' }) }
            { Import-HrConfig -Path $script:configPath } | Should -Throw '*Invalid host*'

            Write-ConfigObject @{ schemaVersion=1; gateways=@(@{ name='lab-gw'; host='192.0.2.11'; user='-oProxyCommand=calc'; identityFile='~/.ssh/key' }) }
            { Import-HrConfig -Path $script:configPath } | Should -Throw '*Invalid user*'

            Write-ConfigObject @{ schemaVersion=1; gateways=@(@{ name='lab-gw'; host='192.0.2.11'; user='EXAMPLE\alice'; identityFile='~/.ssh/key'; targets=@(@{ name='bastion'; host='-bad.example.com'; user='-baduser' }) }) }
            try {
                Import-HrConfig -Path $script:configPath
                throw 'expected validation to fail'
            } catch {
                $_.Exception.Message | Should -Match "Invalid host for target 'bastion'"
                $_.Exception.Message | Should -Match "Invalid user for target 'bastion'"
            }
        }

        It 'rejects double quotes in identityFile' {
            Write-ConfigObject @{ schemaVersion=1; gateways=@(@{ name='lab-gw'; host='192.0.2.11'; user='EXAMPLE\alice'; identityFile='~/.ssh/bad"key' }) }
            { Import-HrConfig -Path $script:configPath } | Should -Throw '*Invalid identityFile*'

            Write-ConfigObject @{ schemaVersion=1; gateways=@(@{ name='lab-gw'; host='192.0.2.11'; user='EXAMPLE\alice'; identityFile='~/.ssh/key'; targets=@(@{ name='bastion'; host='bastion.example.com'; identityFile='~/.ssh/bad"key' }) }) }
            { Import-HrConfig -Path $script:configPath } | Should -Throw "*Invalid identityFile for target 'bastion'*"
        }
    }
}
