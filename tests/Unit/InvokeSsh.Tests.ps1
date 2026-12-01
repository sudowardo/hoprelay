$modulePath = Resolve-Path (Join-Path $PSScriptRoot '..\..\src\HopRelay\HopRelay.psd1')
Import-Module $modulePath -Force

InModuleScope HopRelay {
    Describe 'Invoke-HrSsh' {
        BeforeEach {
            $script:gateway = [pscustomobject]@{ name='lab-gw'; host='192.0.2.11'; port=22; user='EXAMPLE\alice'; identityFile=(Join-Path $TestDrive 'id_ed25519') }
            $script:startCalls = @()
            Mock Start-Process {
                $call = @{ FilePath=$FilePath; ArgumentList=[string]$ArgumentList; StdinPath=$RedirectStandardInput; StdinBytes=$null }
                # The redirected file is deleted as soon as the call returns, so its content is captured here.
                if ($RedirectStandardInput) { $call.StdinBytes = [IO.File]::ReadAllBytes($RedirectStandardInput) }
                $script:startCalls += $call
                [IO.File]::WriteAllText($RedirectStandardOutput, 'remote output')
                return [pscustomobject]@{ ExitCode = 0 }
            }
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
    }
}
