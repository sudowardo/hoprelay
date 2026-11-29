function Get-HrHostKeyFingerprint {
    [CmdletBinding()]
    param()
    $keyPath = Join-Path $env:ProgramData 'ssh\ssh_host_ed25519_key.pub'
    if (-not (Test-Path -LiteralPath $keyPath -PathType Leaf)) { return $null }
    $sshKeygen = @(Get-Command ssh-keygen -CommandType Application -ErrorAction SilentlyContinue)
    if ($sshKeygen.Count -eq 0) { return $null }
    $sshKeygenPath = $sshKeygen[0].Path
    $output = & $sshKeygenPath -lf $keyPath 2>$null
    if ($LASTEXITCODE -ne 0) { return $null }
    foreach ($line in @($output)) {
        foreach ($token in @([string]$line -split '\s+')) {
            if ($token.StartsWith('SHA256:')) { return $token }
        }
    }
    return $null
}
