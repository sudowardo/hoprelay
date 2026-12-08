function Invoke-HrSsh {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory=$true)][psobject]$Gateway,
        [Parameter(Mandatory=$true)][string]$RemoteCommand,
        [string]$StandardInput,
        [ValidateRange(1, [int]::MaxValue)][int]$TimeoutSeconds = 30
    )
    $sshCommands = @(Get-Command ssh -CommandType Application -ErrorAction SilentlyContinue | Where-Object { $null -ne $_ })
    if ($sshCommands.Count -eq 0) {
        throw 'ssh was not found on PATH. Install OpenSSH client tools before running HopRelay diagnostics.'
    }

    $identity = Expand-HrHomePath -Path $Gateway.identityFile
    $hasStandardInput = $PSBoundParameters.ContainsKey('StandardInput')
    $arguments = @('-F','none')
    # -n detaches stdin so ssh cannot swallow the caller's input; it has to go when the remote command reads a payload from stdin.
    if (-not $hasStandardInput) { $arguments += '-n' }
    $arguments += @(
        '-T',
        '-o','BatchMode=yes',
        '-o','ConnectTimeout=5',
        '-o','ServerAliveInterval=5',
        '-o','ServerAliveCountMax=3',
        '-o','IdentitiesOnly=yes',
        '-i',$identity,
        '-p',([string]$Gateway.port),
        '-l',$Gateway.user,
        '--',
        $Gateway.host,
        $RemoteCommand
    )
    $stdoutPath = [IO.Path]::GetTempFileName()
    $stderrPath = [IO.Path]::GetTempFileName()
    $stdinPath = $null
    $process = $null
    try {
        # Start-Process joins string arrays without re-quoting them, so paths containing spaces need an explicit native command line.
        $argumentLine = Join-HrNativeArgumentLine -Arguments $arguments
        $startParams = @{
            FilePath = 'ssh'
            ArgumentList = $argumentLine
            NoNewWindow = $true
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
        # Windows PowerShell 5.1 only populates ExitCode on a non-awaited process after its Handle has been touched.
        $null = $process.Handle
        $finished = Wait-HrProcess -Process $process -TimeoutMilliseconds ($TimeoutSeconds * 1000)
        if (-not $finished) {
            Stop-HrProcess -Process $process
            $timeoutStderr = "ssh did not finish within $TimeoutSeconds seconds."
            $capturedStderr = [IO.File]::ReadAllText($stderrPath).Trim()
            if (-not [string]::IsNullOrWhiteSpace($capturedStderr)) {
                $timeoutStderr = "$timeoutStderr $capturedStderr"
            }
            return [pscustomobject]@{
                ExitCode = 124
                StdOut = [IO.File]::ReadAllText($stdoutPath)
                StdErr = $timeoutStderr
            }
        }
        [pscustomobject]@{
            ExitCode = $process.ExitCode
            StdOut = [IO.File]::ReadAllText($stdoutPath)
            StdErr = [IO.File]::ReadAllText($stderrPath)
        }
    }
    finally {
        if ($process -is [System.IDisposable]) {
            $process.Dispose()
        }
        # Temp-file cleanup is best-effort because the SSH result has already been captured.
        $tempPaths = @($stdoutPath, $stderrPath)
        if ($null -ne $stdinPath) { $tempPaths += $stdinPath }
        Remove-Item -LiteralPath $tempPaths -Force -ErrorAction SilentlyContinue
    }
}
