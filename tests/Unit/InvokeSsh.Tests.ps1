$modulePath = Resolve-Path (Join-Path $PSScriptRoot '..\..\src\HopRelay\HopRelay.psd1')
Import-Module $modulePath -Force

InModuleScope HopRelay {
    Describe 'Invoke-HrSsh' {
        BeforeEach {
            $script:gateway = [pscustomobject]@{ name='lab-gw'; host='192.0.2.11'; port=22; user='EXAMPLE\alice'; identityFile=(Join-Path $TestDrive 'id_ed25519') }
            $script:startCalls = @()
            $script:waitResult = $true
            $script:waitCalls = @()
            Mock Start-Process {
                $call = @{ FilePath=$FilePath; ArgumentList=[string]$ArgumentList; StdinPath=$RedirectStandardInput; StdinBytes=$null }
                # The redirected file is deleted as soon as the call returns, so its content is captured here.
                if ($RedirectStandardInput) { $call.StdinBytes = [IO.File]::ReadAllBytes($RedirectStandardInput) }
                $script:startCalls += $call
                [IO.File]::WriteAllText($RedirectStandardOutput, 'remote output')
                return [pscustomobject]@{ ExitCode = 0; Handle = 0 }
            }
            Mock Wait-HrProcess {
                $script:waitCalls += @{ TimeoutMilliseconds = $TimeoutMilliseconds }
                return $script:waitResult
            }
            Mock Stop-HrProcess { }
        }

        It 'keeps -n and leaves stdin alone when no StandardInput is supplied' {
            $result = Invoke-HrSsh -Gateway $script:gateway -RemoteCommand 'hostname'
            $result.ExitCode | Should -Be 0
            $result.StdOut | Should -Be 'remote output'
            $script:startCalls.Count | Should -Be 1
            $script:startCalls[0].FilePath | Should -Be 'ssh'
            (" $($script:startCalls[0].ArgumentList) ") | Should -Match ' -n '
            $script:startCalls[0].StdinPath | Should -BeNullOrEmpty
        }

        It 'drops -n and redirects stdin from a BOM-less UTF-8 file holding the text' {
            $text = "Write-Output 'caf$([char]0xE9)'`n"
            $result = Invoke-HrSsh -Gateway $script:gateway -RemoteCommand 'powershell -EncodedCommand AAAA' -StandardInput $text
            $result.StdOut | Should -Be 'remote output'
            $script:startCalls.Count | Should -Be 1
            (" $($script:startCalls[0].ArgumentList) ") | Should -Not -Match ' -n '
            $script:startCalls[0].ArgumentList | Should -Match '192\.0\.2\.11 "powershell -EncodedCommand AAAA"$'
            $script:startCalls[0].StdinPath | Should -Not -BeNullOrEmpty
            $expected = (New-Object Text.UTF8Encoding $false).GetBytes($text)
            [Convert]::ToBase64String($script:startCalls[0].StdinBytes) | Should -Be ([Convert]::ToBase64String($expected))
            Test-Path -LiteralPath $script:startCalls[0].StdinPath | Should -BeFalse
        }

        It 'passes ServerAlive options so a dead connection cannot hang forever' {
            Invoke-HrSsh -Gateway $script:gateway -RemoteCommand 'hostname' | Out-Null
            $script:startCalls[0].ArgumentList | Should -Match 'ServerAliveInterval=5'
            $script:startCalls[0].ArgumentList | Should -Match 'ServerAliveCountMax=3'
        }

        It 'kills ssh and reports exit code 124 when the wait times out' {
            $script:waitResult = $false
            $result = Invoke-HrSsh -Gateway $script:gateway -RemoteCommand 'hostname' -TimeoutSeconds 7
            $result.ExitCode | Should -Be 124
            $result.StdErr | Should -Match 'did not finish within 7 seconds'
            $result.StdOut | Should -Be 'remote output'
            $script:waitCalls.Count | Should -Be 1
            $script:waitCalls[0].TimeoutMilliseconds | Should -Be 7000
            Should -Invoke Stop-HrProcess -Exactly 1
        }

        It 'does not kill ssh when the wait finishes' {
            $script:waitResult = $true
            $result = Invoke-HrSsh -Gateway $script:gateway -RemoteCommand 'hostname'
            $result.ExitCode | Should -Be 0
            Should -Not -Invoke Stop-HrProcess
        }

        It 'passes -- before the gateway host to prevent option injection' {
            Invoke-HrSsh -Gateway $script:gateway -RemoteCommand 'hostname' | Out-Null
            $script:startCalls[0].ArgumentList | Should -Match '-- 192\.0\.2\.11 hostname$'
        }

        It 'throws a clear error when ssh is not on PATH' {
            Mock Get-Command { }
            { Invoke-HrSsh -Gateway $script:gateway -RemoteCommand 'hostname' } | Should -Throw '*ssh was not found on PATH*'
            Should -Not -Invoke Start-Process
        }
    }
}
