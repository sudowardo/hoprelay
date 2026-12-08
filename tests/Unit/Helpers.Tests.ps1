$modulePath = Resolve-Path (Join-Path $PSScriptRoot '..\..\src\HopRelay\HopRelay.psd1')
Import-Module $modulePath -Force

InModuleScope HopRelay {
    Describe 'Join-HrNativeArgumentLine' {
        It 'keeps plain arguments unquoted' {
            Join-HrNativeArgumentLine -Arguments @('ssh', '-p', '22', '192.0.2.10', 'C:\Users\alice\key') |
                Should -Be 'ssh -p 22 192.0.2.10 C:\Users\alice\key'
        }

        It 'quotes empty string arguments as empty quotes' {
            Join-HrNativeArgumentLine -Arguments @('-N', '', '-f') | Should -Be '-N "" -f'
            Join-HrNativeArgumentLine -Arguments @('') | Should -Be '""'
        }

        It 'wraps arguments containing whitespace in double quotes' {
            Join-HrNativeArgumentLine -Arguments @('C:\Program Files\OpenSSH\ssh.exe', 'hello world') |
                Should -Be '"C:\Program Files\OpenSSH\ssh.exe" "hello world"'
        }

        It 'doubles trailing backslashes before the closing quote' {
            Join-HrNativeArgumentLine -Arguments @('C:\My Folder\') | Should -Be '"C:\My Folder\\"'
            Join-HrNativeArgumentLine -Arguments @('C:\My Folder\\') | Should -Be '"C:\My Folder\\\\"'
        }

        It 'escapes embedded double quotes and preceding backslashes per Windows CRT rules' {
            Join-HrNativeArgumentLine -Arguments @('a"b') | Should -Be '"a\"b"'
            Join-HrNativeArgumentLine -Arguments @('a\"b') | Should -Be '"a\\\"b"'
            Join-HrNativeArgumentLine -Arguments @('a\\"b') | Should -Be '"a\\\\\"b"'
            Join-HrNativeArgumentLine -Arguments @('a\b "c"') | Should -Be '"a\b \"c\""'
        }

        It 'returns an empty string for an empty argument collection' {
            Join-HrNativeArgumentLine -Arguments @() | Should -Be ''
        }
    }

    Describe 'Test-HrTcpPort' {
        It 'returns true when a local TCP listener is accepting connections' {
            $listener = New-Object System.Net.Sockets.TcpListener ([System.Net.IPAddress]::Loopback, 0)
            $listener.Start()
            try {
                $port = ([System.Net.IPEndPoint]$listener.LocalEndpoint).Port
                Test-HrTcpPort -HostName '127.0.0.1' -Port $port -TimeoutMilliseconds 2000 | Should -BeTrue
            }
            finally {
                $listener.Stop()
            }
        }

        It 'returns false without throwing against a closed local port' {
            $listener = New-Object System.Net.Sockets.TcpListener ([System.Net.IPAddress]::Loopback, 0)
            $listener.Start()
            $port = ([System.Net.IPEndPoint]$listener.LocalEndpoint).Port
            $listener.Stop()

            $script:closedPortResult = $null
            { $script:closedPortResult = Test-HrTcpPort -HostName '127.0.0.1' -Port $port -TimeoutMilliseconds 1000 } |
                Should -Not -Throw
            $script:closedPortResult | Should -BeFalse
        }
    }

    Describe 'Test-HrAdminOnlyAcl' {
        BeforeAll {
            function New-FakeAce {
                param(
                    [string]$Sid,
                    [System.Security.AccessControl.AccessControlType]$AccessControlType = [System.Security.AccessControl.AccessControlType]::Allow,
                    [System.Security.AccessControl.FileSystemRights]$FileSystemRights = [System.Security.AccessControl.FileSystemRights]::FullControl,
                    [bool]$IsInherited = $false
                )
                return [pscustomobject]@{
                    IdentityReference = (New-Object System.Security.Principal.SecurityIdentifier $Sid)
                    AccessControlType = $AccessControlType
                    FileSystemRights  = $FileSystemRights
                    IsInherited       = $IsInherited
                }
            }

            $script:adminSid = 'S-1-5-32-544'
            $script:systemSid = 'S-1-5-18'
            $script:usersSid = 'S-1-5-32-545'
            $script:dummyPath = 'C:\example\administrators_authorized_keys'
        }

        It 'returns true when protected and granted FullControl only to Administrators and SYSTEM' {
            $acl = [pscustomobject]@{
                AreAccessRulesProtected = $true
                Access                  = @(
                    (New-FakeAce -Sid $script:adminSid),
                    (New-FakeAce -Sid $script:systemSid)
                )
            }
            Mock Get-Acl { $acl }
            Test-HrAdminOnlyAcl -Path $script:dummyPath | Should -BeTrue
        }

        It 'returns false when inheritance is not protected' {
            $acl = [pscustomobject]@{
                AreAccessRulesProtected = $false
                Access                  = @(
                    (New-FakeAce -Sid $script:adminSid),
                    (New-FakeAce -Sid $script:systemSid)
                )
            }
            Mock Get-Acl { $acl }
            Test-HrAdminOnlyAcl -Path $script:dummyPath | Should -BeFalse
        }

        It 'returns false when an extra SID is present' {
            $acl = [pscustomobject]@{
                AreAccessRulesProtected = $true
                Access                  = @(
                    (New-FakeAce -Sid $script:adminSid),
                    (New-FakeAce -Sid $script:systemSid),
                    (New-FakeAce -Sid $script:usersSid)
                )
            }
            Mock Get-Acl { $acl }
            Test-HrAdminOnlyAcl -Path $script:dummyPath | Should -BeFalse
        }

        It 'returns false when an ACE is Deny, inherited, or not FullControl' {
            $denyAcl = [pscustomobject]@{
                AreAccessRulesProtected = $true
                Access                  = @(
                    (New-FakeAce -Sid $script:adminSid -AccessControlType ([System.Security.AccessControl.AccessControlType]::Deny)),
                    (New-FakeAce -Sid $script:systemSid)
                )
            }
            Mock Get-Acl { $denyAcl }
            Test-HrAdminOnlyAcl -Path $script:dummyPath | Should -BeFalse

            $inheritedAcl = [pscustomobject]@{
                AreAccessRulesProtected = $true
                Access                  = @(
                    (New-FakeAce -Sid $script:adminSid -IsInherited $true),
                    (New-FakeAce -Sid $script:systemSid)
                )
            }
            Mock Get-Acl { $inheritedAcl }
            Test-HrAdminOnlyAcl -Path $script:dummyPath | Should -BeFalse

            $readOnlyAcl = [pscustomobject]@{
                AreAccessRulesProtected = $true
                Access                  = @(
                    (New-FakeAce -Sid $script:adminSid -FileSystemRights ([System.Security.AccessControl.FileSystemRights]::Read)),
                    (New-FakeAce -Sid $script:systemSid)
                )
            }
            Mock Get-Acl { $readOnlyAcl }
            Test-HrAdminOnlyAcl -Path $script:dummyPath | Should -BeFalse
        }

        It 'returns false when only one required SID is present or duplicated' {
            $singleAcl = [pscustomobject]@{
                AreAccessRulesProtected = $true
                Access                  = @(
                    (New-FakeAce -Sid $script:systemSid)
                )
            }
            Mock Get-Acl { $singleAcl }
            Test-HrAdminOnlyAcl -Path $script:dummyPath | Should -BeFalse

            $duplicateAcl = [pscustomobject]@{
                AreAccessRulesProtected = $true
                Access                  = @(
                    (New-FakeAce -Sid $script:systemSid),
                    (New-FakeAce -Sid $script:systemSid)
                )
            }
            Mock Get-Acl { $duplicateAcl }
            Test-HrAdminOnlyAcl -Path $script:dummyPath | Should -BeFalse
        }
    }

    Describe 'Expand-HrHomePath' {
        BeforeAll {
            $script:userProfile = [Environment]::GetFolderPath('UserProfile')
        }

        It 'expands bare tilde to the user profile directory' {
            Expand-HrHomePath -Path '~' | Should -Be $script:userProfile
        }

        It 'expands forward-slash and backslash tilde prefixes' {
            Expand-HrHomePath -Path '~/foo' | Should -Be (Join-Path $script:userProfile 'foo')
            Expand-HrHomePath -Path '~\foo\bar' | Should -Be (Join-Path $script:userProfile 'foo\bar')
        }

        It 'leaves absolute paths untouched' {
            Expand-HrHomePath -Path 'C:\example\keys\id_ed25519' | Should -Be 'C:\example\keys\id_ed25519'
        }
    }

    Describe 'ConvertTo-HrHashtable' {
        It 'returns null for null input' {
            $result = ConvertTo-HrHashtable -InputObject $null
            ($null -eq $result) | Should -BeTrue
        }

        It 'returns an existing hashtable as-is' {
            $existing = @{ host = '192.0.2.10'; port = 22 }
            $result = ConvertTo-HrHashtable -InputObject $existing
            [object]::ReferenceEquals($existing, $result) | Should -BeTrue
        }

        It 'converts a PSCustomObject to a hashtable with matching properties' {
            $obj = [pscustomobject]@{
                host = '198.51.100.5'
                port = 2222
                note = $null
            }
            $result = ConvertTo-HrHashtable -InputObject $obj
            ($result -is [hashtable]) | Should -BeTrue
            $result.Count | Should -Be 3
            $result['host'] | Should -Be '198.51.100.5'
            $result['port'] | Should -Be 2222
            $result.ContainsKey('note') | Should -BeTrue
            ($null -eq $result['note']) | Should -BeTrue
        }
    }

    Describe 'Save-HrStateFile' {
        It 'creates missing parent directories, writes UTF-8 without BOM JSON, leaves no tmp file, and overwrites cleanly' {
            $statePath = Join-Path $TestDrive 'nested\state\hoprelay-state.json'
            $tmpPath = "$statePath.tmp"

            Save-HrStateFile -Path $statePath -State @{ schemaVersion = 1; host = '203.0.113.10' }

            Test-Path -LiteralPath $statePath -PathType Leaf | Should -BeTrue
            Test-Path -LiteralPath $tmpPath | Should -BeFalse

            $bytes = [IO.File]::ReadAllBytes($statePath)
            $hasBom = ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF)
            $hasBom | Should -BeFalse

            $parsed = [IO.File]::ReadAllText($statePath) | ConvertFrom-Json
            $parsed.schemaVersion | Should -Be 1
            $parsed.host | Should -Be '203.0.113.10'

            Save-HrStateFile -Path $statePath -State @{ schemaVersion = 1; host = '203.0.113.20'; updated = $true }

            Test-Path -LiteralPath $tmpPath | Should -BeFalse
            $updated = [IO.File]::ReadAllText($statePath) | ConvertFrom-Json
            $updated.host | Should -Be '203.0.113.20'
            $updated.updated | Should -BeTrue
        }
    }
}
