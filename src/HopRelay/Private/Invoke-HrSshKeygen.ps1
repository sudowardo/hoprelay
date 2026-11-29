function Invoke-HrSshKeygen {
    [CmdletBinding()]
    param([Parameter(Mandatory=$true)][string]$Path)
    $sshKeygen = @(Get-Command ssh-keygen -CommandType Application -ErrorAction SilentlyContinue)
    if ($sshKeygen.Count -eq 0) {
        throw 'ssh-keygen was not found on PATH. Install OpenSSH client tools before generating a key.'
    }
    $parent = Split-Path -Parent $Path
    if (-not [string]::IsNullOrEmpty($parent) -and -not (Test-Path -LiteralPath $parent)) {
        New-Item -ItemType Directory -Path $parent -Force | Out-Null
    }
    $sshKeygenPath = $sshKeygen[0].Path
    & $sshKeygenPath -t ed25519 -f $Path -C hoprelay
    if ($LASTEXITCODE -ne 0) {
        throw "ssh-keygen failed with exit code $LASTEXITCODE."
    }
}
