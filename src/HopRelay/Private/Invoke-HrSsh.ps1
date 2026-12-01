function Invoke-HrSsh {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory=$true)][psobject]$Gateway,
        [Parameter(Mandatory=$true)][string]$RemoteCommand,
        [string]$StandardInput
    )
    $identity = Expand-HrHomePath -Path $Gateway.identityFile
    $hasStandardInput = $PSBoundParameters.ContainsKey('StandardInput')
    $arguments = @('-F','none')
    # -n detaches stdin so ssh cannot swallow the caller's input; it has to go when the remote command reads a payload from stdin.
    if (-not $hasStandardInput) { $arguments += '-n' }
    $arguments += @(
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
    $stdinPath = $null
    try {
        # Start-Process joins string arrays without re-quoting them, so paths containing spaces need an explicit native command line.
        $argumentLine = Join-HrNativeArgumentLine -Arguments $arguments
        $startParams = @{
            FilePath = 'ssh'
            ArgumentList = $argumentLine
            NoNewWindow = $true
            Wait = $true
            PassThru = $true
            RedirectStandardOutput = $stdoutPath
            RedirectStandardError = $stderrPath
        }
        if ($hasStandardInput) {
            $stdinPath = [IO.Path]::GetTempFileName()
            Write-HrUtf8NoBomFile -Path $stdinPath -Content $StandardInput
            $startParams['RedirectStandardInput'] = $stdinPath
        }
        $process = Start-Process @startParams
        [pscustomobject]@{
            ExitCode = $process.ExitCode
            StdOut = [IO.File]::ReadAllText($stdoutPath)
            StdErr = [IO.File]::ReadAllText($stderrPath)
        }
    }
    finally {
        # Temp-file cleanup is best-effort because the SSH result has already been captured.
        $tempPaths = @($stdoutPath, $stderrPath)
        if ($null -ne $stdinPath) { $tempPaths += $stdinPath }
        Remove-Item -LiteralPath $tempPaths -Force -ErrorAction SilentlyContinue
    }
}
