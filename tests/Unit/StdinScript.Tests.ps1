$modulePath = Resolve-Path (Join-Path $PSScriptRoot '..\..\src\HopRelay\HopRelay.psd1')
Import-Module $modulePath -Force

InModuleScope HopRelay {
    Describe 'ConvertTo-HrStdinScriptPayload' {
        It 'appends exactly one terminator line' {
            $payload = ConvertTo-HrStdinScriptPayload -Script "Write-Output 'hello'"
            $payload | Should -BeExactly "Write-Output 'hello'`n#HOPRELAY-END-OF-SCRIPT`n"
            @([regex]::Matches($payload, '#HOPRELAY-END-OF-SCRIPT')).Count | Should -Be 1
        }

        It 'trims trailing newlines before the terminator' {
            $payload = ConvertTo-HrStdinScriptPayload -Script "Write-Output 'hello'`r`n`r`n"
            $payload | Should -BeExactly "Write-Output 'hello'`n#HOPRELAY-END-OF-SCRIPT`n"
        }

        It 'throws when the script already contains the terminator line' {
            { ConvertTo-HrStdinScriptPayload -Script "Write-Output 'a'`n#HOPRELAY-END-OF-SCRIPT`nWrite-Output 'b'" } | Should -Throw '*reserved terminator line*'
        }

        It 'throws even when the terminator line has trailing whitespace' {
            { ConvertTo-HrStdinScriptPayload -Script "#HOPRELAY-END-OF-SCRIPT  " } | Should -Throw '*reserved terminator line*'
        }
    }

    Describe 'stdin script stub end to end' {
        BeforeEach {
            $script:testRoot = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
            New-Item -ItemType Directory -Path $script:testRoot -Force | Out-Null
        }

        It 'runs a large UTF-8 payload locally and stops at the terminator' {
            # Long enough to hit the Windows OpenSSH Server end-of-input hang when read with ReadToEnd.
            $padding = ('# padding line to grow the payload beyond six thousand characters' * 120) -join "`n"
            $body = "Write-Output ('caf' + [char]0xE9 + '-' + (2+3))`n$padding"
            $payload = (ConvertTo-HrStdinScriptPayload -Script $body) + "Write-Output 'GARBAGE-AFTER-TERMINATOR'"
            $payload.Length | Should -BeGreaterThan 6000
            $stdinFile = Join-Path $script:testRoot 'stdin.txt'
            Write-HrUtf8NoBomFile -Path $stdinFile -Content $payload
            $stdoutFile = Join-Path $script:testRoot 'stdout.txt'
            $stderrFile = Join-Path $script:testRoot 'stderr.txt'
            $command = Get-HrStdinScriptCommand
            $process = Start-Process -FilePath 'cmd.exe' -ArgumentList "/c $command" -NoNewWindow -PassThru `
                -RedirectStandardInput $stdinFile -RedirectStandardOutput $stdoutFile -RedirectStandardError $stderrFile
            $null = $process.Handle
            $finished = $process.WaitForExit(15000)
            if (-not $finished) { $process.Kill() }
            $finished | Should -BeTrue -Because 'the stub must stop at the terminator instead of waiting for end-of-input'
            $process.ExitCode | Should -Be 0
            $output = [IO.File]::ReadAllText($stdoutFile, [Console]::OutputEncoding)
            $output.Trim() | Should -BeExactly "caf$([char]0xE9)-5"
            $output | Should -Not -Match 'GARBAGE-AFTER-TERMINATOR'
        }

        It 'decodes a literal non-ASCII character as UTF-8' {
            $body = "Write-Output 'caf$([char]0xE9)'"
            $payload = ConvertTo-HrStdinScriptPayload -Script $body
            $stdinFile = Join-Path $script:testRoot 'stdin2.txt'
            Write-HrUtf8NoBomFile -Path $stdinFile -Content $payload
            $stdoutFile = Join-Path $script:testRoot 'stdout2.txt'
            $stderrFile = Join-Path $script:testRoot 'stderr2.txt'
            $command = Get-HrStdinScriptCommand
            $process = Start-Process -FilePath 'cmd.exe' -ArgumentList "/c $command" -NoNewWindow -PassThru `
                -RedirectStandardInput $stdinFile -RedirectStandardOutput $stdoutFile -RedirectStandardError $stderrFile
            $null = $process.Handle
            $finished = $process.WaitForExit(15000)
            if (-not $finished) { $process.Kill() }
            $finished | Should -BeTrue
            [IO.File]::ReadAllText($stdoutFile, [Console]::OutputEncoding).Trim() | Should -BeExactly "caf$([char]0xE9)"
        }
    }
}
