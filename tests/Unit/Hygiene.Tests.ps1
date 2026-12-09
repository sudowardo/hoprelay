Describe 'repository hygiene' {
    BeforeAll {
        $repoRoot = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
        $script:files = @()
        $usedGit = $false
        $git = Get-Command git -ErrorAction SilentlyContinue
        if ($null -ne $git) {
            $previousEap = $ErrorActionPreference
            try {
                $ErrorActionPreference = 'Continue'
                $gitLines = @(& $git.Source -C $repoRoot -c core.quotepath=false ls-files --cached --others --exclude-standard --exclude='target/' --exclude='.tools/' 2>$null)
                $gitExitCode = $LASTEXITCODE
            }
            finally {
                $ErrorActionPreference = $previousEap
            }
            if ($gitExitCode -eq 0) {
                $usedGit = $true
                $script:files = @(
                    $gitLines |
                        Where-Object {
                            -not [string]::IsNullOrWhiteSpace($_) -and
                            $_ -notmatch '(^|[\\/])(\.git|\.tools|target)[\\/]'
                        } |
                        Sort-Object -Unique |
                        ForEach-Object { Join-Path $repoRoot ($_ -replace '/', '\') } |
                        Where-Object { Test-Path -LiteralPath $_ -PathType Leaf } |
                        ForEach-Object { Get-Item -LiteralPath $_ }
                )
            }
        }
        if (-not $usedGit) {
            $script:files = @(Get-ChildItem -LiteralPath $repoRoot -Recurse -File | Where-Object {
                $_.FullName -notmatch '[\\/](\.git|\.tools|target)[\\/]'
            })
        }
    }

    It 'contains only documentation/example IP literals' {
        $script:files.Count | Should -BeGreaterThan 0
        $allowedPattern = '^(127\.\d{1,3}\.\d{1,3}\.\d{1,3}|0\.0\.0\.0|192\.0\.2\.\d{1,3}|198\.51\.100\.\d{1,3}|203\.0\.113\.\d{1,3})$'
        foreach ($file in $script:files) {
            if ($file.Name -eq 'Cargo.lock') { continue }
            $text = [IO.File]::ReadAllText($file.FullName)
            # OpenSSH.Server~~~~0.0.1.0 is a capability version, not an IP literal.
            foreach ($match in [regex]::Matches($text, '(?<!OpenSSH\.Server~~~~)\b(?:\d{1,3}\.){3}\d{1,3}\b')) {
                $parsedIp = $null
                if (-not [System.Net.IPAddress]::TryParse($match.Value, [ref]$parsedIp)) { continue }
                $match.Value | Should -Match $allowedPattern -Because "$($file.FullName) contains $($match.Value)"
            }
        }
    }

    It 'contains no private key material' {
        $needle = 'BEGIN ' + 'OPENSSH PRIVATE KEY'
        $genericNeedle = 'BEGIN ' + 'PRIVATE KEY'
        foreach ($file in $script:files) {
            $text = [IO.File]::ReadAllText($file.FullName)
            $text.Contains($needle) | Should -BeFalse -Because $file.FullName
            $text.Contains($genericNeedle) | Should -BeFalse -Because $file.FullName
        }
    }
}
