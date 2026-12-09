$modulePath = Resolve-Path (Join-Path $PSScriptRoot '..\..\src\HopRelay\HopRelay.psd1')
Import-Module $modulePath -Force

Describe 'HopRelay managed hosts' {
    BeforeEach {
        $script:root = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $script:root -Force | Out-Null
        $script:configPath = Join-Path $script:root 'config.json'
        $script:hostsPath = Join-Path $script:root 'hosts'
        $script:config = [ordered]@{
            schemaVersion = 1
            gateways = @(
                [ordered]@{
                    name = 'lab-gw'
                    host = '192.0.2.11'
                    port = 22
                    user = 'EXAMPLE\alice'
                    identityFile = '~/.ssh/key'
                    targets = @(
                        [ordered]@{
                            name = 'alfresco-dev'
                            host = 'alfresco-dev.example.com'
                            port = 443
                            localPort = 443
                            bindAddress = '127.0.10.1'
                            mapHost = $true
                        },
                        [ordered]@{
                            name = 'postgres'
                            host = '192.0.2.50'
                            port = 5432
                            user = 'migrator'
                            localPort = 5432
                            bindAddress = '127.0.10.2'
                            mapHost = $true
                            localHostname = 'migration-db.example.com'
                            viaBastion = [ordered]@{
                                host = 'bastion.example.com'
                                port = 22
                                user = 'ops'
                                identityFile = '~/.ssh/bastion_rsa'
                                forwardPort = 5433
                                remoteBindHost = '127.0.0.1'
                                openShell = $true
                            }
                        }
                    )
                }
            )
        }
        ($script:config | ConvertTo-Json -Depth 10) | Set-Content -LiteralPath $script:configPath -Encoding utf8
        [IO.File]::WriteAllText($script:hostsPath, "# User comment`r`n127.0.0.1 existing.example.com`r`n")
    }

    It 'reports out-of-sync before syncing and in-sync after Sync-HopRelayHostsFile' {
        $before = Get-HopRelayHostsStatus -ConfigPath $script:configPath -HostsPath $script:hostsPath
        $before.InSync | Should -BeFalse
        @($before.Desired).Count | Should -Be 2
        @($before.Current).Count | Should -Be 0

        $synced = Sync-HopRelayHostsFile -ConfigPath $script:configPath -HostsPath $script:hostsPath
        $synced.InSync | Should -BeTrue
        $synced.Changed | Should -BeTrue

        $text = [IO.File]::ReadAllText($script:hostsPath)
        $text | Should -Match '# User comment'
        $text | Should -Match '127\.0\.0\.1 existing\.example\.com'
        $text | Should -Match '# BEGIN HopRelay managed hosts'
        $text | Should -Match '127\.0\.10\.1 alfresco-dev\.example\.com'
        $text | Should -Match '127\.0\.10\.2 migration-db\.example\.com'
        $text | Should -Match '# END HopRelay managed hosts'

        $after = Get-HopRelayHostsStatus -ConfigPath $script:configPath -HostsPath $script:hostsPath
        $after.InSync | Should -BeTrue
        @($after.Current).Count | Should -Be 2
    }

    It 'removes only the HopRelay managed block on Clear-HopRelayHostsFile' {
        Sync-HopRelayHostsFile -ConfigPath $script:configPath -HostsPath $script:hostsPath | Out-Null
        $cleared = Clear-HopRelayHostsFile -HostsPath $script:hostsPath
        $cleared.Changed | Should -BeTrue

        $text = [IO.File]::ReadAllText($script:hostsPath)
        $text | Should -Match '# User comment'
        $text | Should -Match '127\.0\.0\.1 existing\.example\.com'
        $text | Should -Not -Match 'BEGIN HopRelay managed hosts'
        $text | Should -Not -Match 'alfresco-dev\.example\.com'
    }

    It 'supports WhatIf on Sync-HopRelayHostsFile and Clear-HopRelayHostsFile without modifying the file' {
        $original = [IO.File]::ReadAllText($script:hostsPath)
        Sync-HopRelayHostsFile -ConfigPath $script:configPath -HostsPath $script:hostsPath -WhatIf | Out-Null
        [IO.File]::ReadAllText($script:hostsPath) | Should -Be $original

        Sync-HopRelayHostsFile -ConfigPath $script:configPath -HostsPath $script:hostsPath | Out-Null
        $withBlock = [IO.File]::ReadAllText($script:hostsPath)
        Clear-HopRelayHostsFile -HostsPath $script:hostsPath -WhatIf | Out-Null
        [IO.File]::ReadAllText($script:hostsPath) | Should -Be $withBlock
    }

    It 'round-trips GetHostsStatus, SyncHosts, and ClearHosts through Invoke-HopRelayBridgeRequest' {
        $statusReq = [ordered]@{ action='GetHostsStatus'; params=[ordered]@{ configPath=$script:configPath; hostsPath=$script:hostsPath } }
        $statusRes = Invoke-HopRelayBridgeRequest -RequestJson ($statusReq | ConvertTo-Json -Depth 8 -Compress) | ConvertFrom-Json
        $statusRes.ok | Should -BeTrue
        $statusRes.data.inSync | Should -BeFalse
        @($statusRes.data.desired).Count | Should -Be 2

        $syncReq = [ordered]@{ action='SyncHosts'; params=[ordered]@{ configPath=$script:configPath; hostsPath=$script:hostsPath } }
        $syncRes = Invoke-HopRelayBridgeRequest -RequestJson ($syncReq | ConvertTo-Json -Depth 8 -Compress) | ConvertFrom-Json
        $syncRes.ok | Should -BeTrue
        $syncRes.data.inSync | Should -BeTrue

        $clearReq = [ordered]@{ action='ClearHosts'; params=[ordered]@{ hostsPath=$script:hostsPath } }
        $clearRes = Invoke-HopRelayBridgeRequest -RequestJson ($clearReq | ConvertTo-Json -Depth 8 -Compress) | ConvertFrom-Json
        $clearRes.ok | Should -BeTrue
        $clearRes.data.changed | Should -BeTrue
    }
}
