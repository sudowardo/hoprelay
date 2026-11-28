function Invoke-HrSsh {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory=$true)][psobject]$Gateway,
        [Parameter(Mandatory=$true)][string]$RemoteCommand
    )
    $identity = Expand-HrHomePath -Path $Gateway.identityFile
    $arguments = @(
        '-F','none',
        '-n',
        '-T',
        '-o','BatchMode=yes',
        '-o','ConnectTimeout=5',
        '-o','IdentitiesOnly=yes',
        '-i',$identity,
        '-p',([string]$Gateway.port),
        '-l',$Gateway.user,
        $Gateway.host,
        $RemoteCommand
    )
    $stdoutPath = [IO.Path]::GetTempFileName()
    $stderrPath = [IO.Path]::GetTempFileName()
    try {
        # Start-Process joins string arrays without re-quoting them, so paths containing spaces need an explicit native command line.
        $argumentLine = Join-HrNativeArgumentLine -Arguments $arguments
        $process = Start-Process -FilePath 'ssh' -ArgumentList $argumentLine -NoNewWindow -Wait -PassThru -RedirectStandardOutput $stdoutPath -RedirectStandardError $stderrPath
        [pscustomobject]@{
            ExitCode = $process.ExitCode
            StdOut = [IO.File]::ReadAllText($stdoutPath)
            StdErr = [IO.File]::ReadAllText($stderrPath)
        }
    }
    finally {
        # Temp-file cleanup is best-effort because the SSH result has already been captured.
        Remove-Item -LiteralPath $stdoutPath,$stderrPath -Force -ErrorAction SilentlyContinue
    }
}
