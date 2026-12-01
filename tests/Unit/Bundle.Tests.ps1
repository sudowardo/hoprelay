$modulePath = Resolve-Path (Join-Path $PSScriptRoot '..\..\src\HopRelay\HopRelay.psd1')
Import-Module $modulePath -Force
$global:HopRelayBundleTestRoot = Resolve-Path (Join-Path $PSScriptRoot '..\..')

InModuleScope HopRelay {
    Describe 'New-HopRelayGatewayBundle' {
        BeforeEach {
            $script:testRoot = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
            New-Item -ItemType Directory -Path $script:testRoot -Force | Out-Null
            $script:configPath = Join-Path $script:testRoot 'config.json'
            $script:keyPath = Join-Path $script:testRoot 'id_ed25519'
            $script:pubPath = "$script:keyPath.pub"
            $script:pubLine = 'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIEexamplekeymaterial= client'
            Write-HrUtf8NoBomFile -Path $script:pubPath -Content ($script:pubLine + "`n")
            $script:gateway = [ordered]@{
                name = 'lab-gw'
                host = '192.0.2.11'
                port = 22
                user = 'EXAMPLE\alice'
                identityFile = $script:keyPath
            }
            $script:configObject = [ordered]@{ schemaVersion = 1; gateways = @($script:gateway) }
            Write-HrUtf8NoBomFile -Path $script:configPath -Content ($script:configObject | ConvertTo-Json -Depth 10)
        }

        It 'creates a complete bundle with keepAwake true and false' {
            $zipTrue = Join-Path $script:testRoot 'bundle-true.zip'
            $result = New-HopRelayGatewayBundle -ClientAddress '192.0.2.20' -OutputPath $zipTrue -ConfigPath $script:configPath -KeepAwake
            $result.Path | Should -Be $zipTrue
            $result.Gateway | Should -Be 'lab-gw'
            $result.AllowedClientAddress | Should -Be '192.0.2.20'
            $result.KeepAwake | Should -BeTrue
            Test-Path -LiteralPath $zipTrue -PathType Leaf | Should -BeTrue

            $extractTrue = Join-Path $script:testRoot 'extracted-true'
            Expand-Archive -Path $zipTrue -DestinationPath $extractTrue
            Test-Path -LiteralPath (Join-Path $extractTrue 'HopRelay\HopRelay.psd1') -PathType Leaf | Should -BeTrue
            foreach ($name in @('Setup-Gateway.cmd','Undo-Gateway.cmd','Invoke-Bundle.ps1','README.txt')) {
                Test-Path -LiteralPath (Join-Path $extractTrue $name) -PathType Leaf | Should -BeTrue
            }
            $bundle = Get-Content -LiteralPath (Join-Path $extractTrue 'bundle.json') -Raw | ConvertFrom-Json
            $bundle.schemaVersion | Should -Be 1
            $bundle.gatewayName | Should -Be 'lab-gw'
            $bundle.allowedClientAddress | Should -Be '192.0.2.20'
            $bundle.publicKey | Should -Be $script:pubLine
            $bundle.sshPort | Should -Be 22
            ($bundle.sshPort -is [int] -or $bundle.sshPort -is [long]) | Should -BeTrue
            $bundle.keepAwake | Should -BeTrue

            $zipFalse = Join-Path $script:testRoot 'bundle-false.zip'
            New-HopRelayGatewayBundle -ClientAddress '192.0.2.20' -OutputPath $zipFalse -ConfigPath $script:configPath | Out-Null
            $extractFalse = Join-Path $script:testRoot 'extracted-false'
            Expand-Archive -Path $zipFalse -DestinationPath $extractFalse
            $bundleFalse = Get-Content -LiteralPath (Join-Path $extractFalse 'bundle.json') -Raw | ConvertFrom-Json
            $bundleFalse.keepAwake | Should -BeFalse
        }

        It 'rejects an invalid IPv4 client address' {
            { New-HopRelayGatewayBundle -ClientAddress 'not-an-address' -OutputPath (Join-Path $script:testRoot 'out.zip') -ConfigPath $script:configPath } | Should -Throw '*not a valid IPv4*'
        }

        It 'throws a clear error when the public key file is missing' {
            Remove-Item -LiteralPath $script:pubPath -Force
            { New-HopRelayGatewayBundle -ClientAddress '192.0.2.20' -OutputPath (Join-Path $script:testRoot 'out.zip') -ConfigPath $script:configPath } | Should -Throw '*Public key file not found*'
        }

        It 'rejects a malformed public key line' {
            Write-HrUtf8NoBomFile -Path $script:pubPath -Content "not a key`n"
            { New-HopRelayGatewayBundle -ClientAddress '192.0.2.20' -OutputPath (Join-Path $script:testRoot 'out.zip') -ConfigPath $script:configPath } | Should -Throw '*valid OpenSSH public key line*'
        }

        It 'throws for an unknown gateway' {
            { New-HopRelayGatewayBundle -ClientAddress '192.0.2.20' -OutputPath (Join-Path $script:testRoot 'out.zip') -ConfigPath $script:configPath -Gateway 'missing-gw' } | Should -Throw "*Unknown gateway 'missing-gw'*"
        }

        It 'requires -Gateway when the config contains multiple gateways' {
            $second = [ordered]@{
                name = 'other-gw'
                host = 'gateway2.example.com'
                port = 22
                user = 'EXAMPLE\alice'
                identityFile = $script:keyPath
            }
            $multi = [ordered]@{ schemaVersion = 1; gateways = @($script:gateway, $second) }
            Write-HrUtf8NoBomFile -Path $script:configPath -Content ($multi | ConvertTo-Json -Depth 10)
            { New-HopRelayGatewayBundle -ClientAddress '192.0.2.20' -OutputPath (Join-Path $script:testRoot 'out.zip') -ConfigPath $script:configPath } | Should -Throw '*specify -Gateway*'
        }

        It 'does not overwrite an existing zip without Force but overwrites it with Force' {
            $zip = Join-Path $script:testRoot 'existing.zip'
            Write-HrUtf8NoBomFile -Path $zip -Content 'not a zip'
            $before = [Convert]::ToBase64String([IO.File]::ReadAllBytes($zip))
            { New-HopRelayGatewayBundle -ClientAddress '192.0.2.20' -OutputPath $zip -ConfigPath $script:configPath } | Should -Throw '*already exists*'
            [Convert]::ToBase64String([IO.File]::ReadAllBytes($zip)) | Should -Be $before

            New-HopRelayGatewayBundle -ClientAddress '192.0.2.20' -OutputPath $zip -ConfigPath $script:configPath -Force | Out-Null
            [Convert]::ToBase64String([IO.File]::ReadAllBytes($zip)) | Should -Not -Be $before
            $extract = Join-Path $script:testRoot 'extracted-overwrite'
            Expand-Archive -Path $zip -DestinationPath $extract
            Test-Path -LiteralPath (Join-Path $extract 'bundle.json') -PathType Leaf | Should -BeTrue
        }

        It 'creates no zip under WhatIf' {
            $zip = Join-Path $script:testRoot 'whatif.zip'
            New-HopRelayGatewayBundle -ClientAddress '192.0.2.20' -OutputPath $zip -ConfigPath $script:configPath -WhatIf | Out-Null
            Test-Path -LiteralPath $zip | Should -BeFalse
        }
    }

    Describe 'Invoke-HopRelayBundle' {
        BeforeEach {
            $script:testRoot = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
            New-Item -ItemType Directory -Path $script:testRoot -Force | Out-Null
            $script:bundleDir = Join-Path $script:testRoot 'bundle'
            New-Item -ItemType Directory -Path $script:bundleDir -Force | Out-Null
            $script:installCall = $null
            $script:uninstallCalls = 0
            Mock Install-HopRelayGateway {
                param($AllowedClientAddress, $PublicKey, $SshPort, $KeepAwake)
                $script:installCall = @{
                    AllowedClientAddress = $AllowedClientAddress
                    PublicKey = $PublicKey
                    SshPort = $SshPort
                    KeepAwakePresent = $PSBoundParameters.ContainsKey('KeepAwake')
                    KeepAwake = [bool]$KeepAwake
                }
                return @([pscustomobject]@{ Step='Sshd'; Status='Applied' })
            }
            Mock Uninstall-HopRelayGateway {
                $script:uninstallCalls++
                return @([pscustomobject]@{ Step='Sshd'; Status='Reverted' })
            }
            Mock Get-HrHostKeyFingerprint { 'SHA256:examplefingerprint' }
        }

        It 'forwards exact install parameters and surfaces the host key fingerprint' {
            $bundleObject = [ordered]@{
                schemaVersion = 1
                gatewayName = 'lab-gw'
                allowedClientAddress = '192.0.2.20'
                publicKey = 'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIEexamplekeymaterial= client'
                sshPort = 2222
                keepAwake = $true
            }
            Write-HrUtf8NoBomFile -Path (Join-Path $script:bundleDir 'bundle.json') -Content ($bundleObject | ConvertTo-Json -Depth 5)
            $result = Invoke-HopRelayBundle -BundlePath $script:bundleDir -Action Install
            $script:installCall.AllowedClientAddress | Should -Be '192.0.2.20'
            $script:installCall.PublicKey | Should -Be 'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIEexamplekeymaterial= client'
            $script:installCall.SshPort | Should -Be 2222
            $script:installCall.KeepAwakePresent | Should -BeTrue
            $script:installCall.KeepAwake | Should -BeTrue
            $result.Action | Should -Be 'Install'
            @($result.Steps).Count | Should -Be 1
            $result.HostKeyFingerprint | Should -Be 'SHA256:examplefingerprint'
            $result.HostKeyDetail | Should -BeNullOrEmpty
        }

        It 'omits KeepAwake when bundle keepAwake is false and reports missing fingerprint detail' {
            Mock Get-HrHostKeyFingerprint { $null }
            $bundleObject = [ordered]@{
                schemaVersion = 1
                gatewayName = 'lab-gw'
                allowedClientAddress = '192.0.2.20'
                publicKey = 'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIEexamplekeymaterial= client'
                sshPort = 22
                keepAwake = $false
            }
            Write-HrUtf8NoBomFile -Path (Join-Path $script:bundleDir 'bundle.json') -Content ($bundleObject | ConvertTo-Json -Depth 5)
            $result = Invoke-HopRelayBundle -BundlePath $script:bundleDir -Action Install
            $script:installCall.KeepAwakePresent | Should -BeFalse
            $result.HostKeyFingerprint | Should -BeNullOrEmpty
            $result.HostKeyDetail | Should -Not -BeNullOrEmpty
        }

        It 'calls uninstall and returns null host key fields' {
            $bundleObject = [ordered]@{ schemaVersion = 1; gatewayName = 'lab-gw' }
            Write-HrUtf8NoBomFile -Path (Join-Path $script:bundleDir 'bundle.json') -Content ($bundleObject | ConvertTo-Json -Depth 5)
            $result = Invoke-HopRelayBundle -BundlePath $script:bundleDir -Action Uninstall
            $script:uninstallCalls | Should -Be 1
            $result.Action | Should -Be 'Uninstall'
            @($result.Steps).Count | Should -Be 1
            $result.HostKeyFingerprint | Should -BeNullOrEmpty
            $result.HostKeyDetail | Should -BeNullOrEmpty
        }

        It 'throws for bad bundle JSON without calling install or uninstall' {
            Write-HrUtf8NoBomFile -Path (Join-Path $script:bundleDir 'bundle.json') -Content '{ not json'
            { Invoke-HopRelayBundle -BundlePath $script:bundleDir -Action Install } | Should -Throw '*not valid JSON*'
            Should -Not -Invoke Install-HopRelayGateway
            Should -Not -Invoke Uninstall-HopRelayGateway
        }
    }

    Describe 'Invoke-Bundle.ps1 resource' {
        It 'parses without syntax errors' {
            $path = Resolve-Path (Join-Path $global:HopRelayBundleTestRoot 'src\HopRelay\Resources\Bundle\Invoke-Bundle.ps1')
            $tokens = $null
            $parseErrors = $null
            [void][System.Management.Automation.Language.Parser]::ParseFile($path, [ref]$tokens, [ref]$parseErrors)
            @($parseErrors).Count | Should -Be 0
        }
    }
}
