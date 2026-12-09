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

        It 'allows low localPort on dedicated 127.0.10.x loopback and separates port namespaces per bindAddress' {
            $t1 = @{ name='alfresco-dev'; host='alfresco-dev.example.com'; port=443; localPort=443; bindAddress='127.0.10.1'; mapHost=$true }
            $t2 = @{ name='alfresco-qa'; host='alfresco-qa.example.com'; port=443; localPort=443; bindAddress='127.0.10.2'; mapHost=$true }
            Write-ConfigObject @{ schemaVersion=1; gateways=@(@{ name='lab-gw'; host='192.0.2.11'; user='EXAMPLE\alice'; identityFile='~/.ssh/key'; targets=@($t1, $t2) }) }
            $loaded = @(Import-HrConfig -Path $script:configPath)[0]
            $loaded.targets.Count | Should -Be 2
            $loaded.targets[0].bindAddress | Should -Be '127.0.10.1'
            $loaded.targets[0].localPort | Should -Be 443
            $loaded.targets[0].mapHost | Should -BeTrue
            $loaded.targets[1].bindAddress | Should -Be '127.0.10.2'
        }

        It 'rejects non-loopback bindAddress, duplicate (bindAddress, localPort), and invalid mapHost hostnames' {
            $badBind = @{ name='svc'; host='svc.example.com'; port=443; localPort=443; bindAddress='192.0.2.50' }
            Write-ConfigObject @{ schemaVersion=1; gateways=@(@{ name='lab-gw'; host='192.0.2.11'; user='EXAMPLE\alice'; identityFile='~/.ssh/key'; targets=@($badBind) }) }
            { Import-HrConfig -Path $script:configPath } | Should -Throw '*Invalid bindAddress*'

            $dup1 = @{ name='svc-a'; host='a.example.com'; port=443; localPort=443; bindAddress='127.0.10.1' }
            $dup2 = @{ name='svc-b'; host='b.example.com'; port=443; localPort=443; bindAddress='127.0.10.1' }
            Write-ConfigObject @{ schemaVersion=1; gateways=@(@{ name='lab-gw'; host='192.0.2.11'; user='EXAMPLE\alice'; identityFile='~/.ssh/key'; targets=@($dup1, $dup2) }) }
            { Import-HrConfig -Path $script:configPath } | Should -Throw '*Duplicate local endpoint 127.0.10.1:443*'

            $ipMap = @{ name='db'; host='192.0.2.50'; port=5432; localPort=5432; bindAddress='127.0.10.3'; mapHost=$true }
            Write-ConfigObject @{ schemaVersion=1; gateways=@(@{ name='lab-gw'; host='192.0.2.11'; user='EXAMPLE\alice'; identityFile='~/.ssh/key'; targets=@($ipMap) }) }
            { Import-HrConfig -Path $script:configPath } | Should -Throw '*Cannot map host*localHostname*'

            $lhMap = @{ name='db'; host='192.0.2.50'; port=5432; localPort=5432; bindAddress='127.0.10.3'; mapHost=$true; localHostname='localhost' }
            Write-ConfigObject @{ schemaVersion=1; gateways=@(@{ name='lab-gw'; host='192.0.2.11'; user='EXAMPLE\alice'; identityFile='~/.ssh/key'; targets=@($lhMap) }) }
            { Import-HrConfig -Path $script:configPath } | Should -Throw '*Invalid localHostname*'
        }

        It 'validates viaBastion targets and probes the bastion endpoint in remote status scripts' {
            $t = @{
                name = 'postgres'
                host = '192.0.2.50'
                port = 5432
                user = 'migrator'
                localPort = 5432
                bindAddress = '127.0.10.4'
                mapHost = $true
                localHostname = 'migration-db.example.com'
                viaBastion = @{
                    host = 'bastion.example.com'
                    port = 22
                    user = 'ops'
                    identityFile = '~/.ssh/bastion_rsa'
                    forwardPort = 5433
                    remoteBindHost = '127.0.0.1'
                    openShell = $true
                }
            }
            Write-ConfigObject @{ schemaVersion=1; gateways=@(@{ name='lab-gw'; host='192.0.2.11'; user='EXAMPLE\alice'; identityFile='~/.ssh/key'; targets=@($t) }) }
            $loaded = @(Import-HrConfig -Path $script:configPath)[0]
            $loaded.targets[0].viaBastion.host | Should -Be 'bastion.example.com'
            $loaded.targets[0].viaBastion.forwardPort | Should -Be 5433
            $loaded.targets[0].viaBastion.openShell | Should -BeTrue

            $statusScript = Get-HrStatusRemoteScript -Targets $loaded.targets -Quick
            $statusScript | Should -Match "host = 'bastion\.example\.com'; port = 22"
            $statusScript | Should -Not -Match "host = '192\.0\.2\.50'"

            $badBastion = @{ name='postgres'; host='192.0.2.50'; port=5432; viaBastion=@{ host='-evil'; user='ops'; identityFile='~/.ssh/key' } }
            Write-ConfigObject @{ schemaVersion=1; gateways=@(@{ name='lab-gw'; host='192.0.2.11'; user='EXAMPLE\alice'; identityFile='~/.ssh/key'; targets=@($badBastion) }) }
            { Import-HrConfig -Path $script:configPath } | Should -Throw '*Invalid viaBastion.host*'
        }
    }
}
