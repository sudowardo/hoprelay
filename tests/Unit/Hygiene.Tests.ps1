Describe 'repository hygiene' {
    BeforeAll {
        $repoRoot = Resolve-Path (Join-Path $PSScriptRoot '..\..')
        $files = Get-ChildItem -LiteralPath $repoRoot -Recurse -File | Where-Object {
            $_.FullName -notmatch '\\.git\\' -and $_.FullName -notmatch '\\.tools\\' -and $_.FullName -notmatch '\\gui\\target\\'
        }
    }

    It 'contains only documentation/example IP literals' {
        $allowedPattern = '^(127\.0\.0\.1|0\.0\.0\.0|192\.0\.2\.\d{1,3}|198\.51\.100\.\d{1,3}|203\.0\.113\.\d{1,3})$'
        foreach ($file in $files) {
            $text = [IO.File]::ReadAllText($file.FullName)
            # OpenSSH.Server~~~~0.0.1.0 is a capability version, not an IP literal.
            foreach ($match in [regex]::Matches($text, '(?<!OpenSSH\.Server~~~~)\b(?:\d{1,3}\.){3}\d{1,3}\b')) {
                $match.Value | Should -Match $allowedPattern -Because "$($file.FullName) contains $($match.Value)"
            }
        }
    }

    It 'contains no private key material' {
        $needle = 'BEGIN ' + 'OPENSSH PRIVATE KEY'
        $genericNeedle = 'BEGIN ' + 'PRIVATE KEY'
        foreach ($file in $files) {
            $text = [IO.File]::ReadAllText($file.FullName)
            $text.Contains($needle) | Should -BeFalse -Because $file.FullName
            $text.Contains($genericNeedle) | Should -BeFalse -Because $file.FullName
        }
    }
}
