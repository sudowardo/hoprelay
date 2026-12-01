function Stop-HrProcess {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory=$true)][psobject]$Process
    )
    $Process.Kill()
    # Give the OS a moment to reap the process so redirected output files are fully written.
    $null = $Process.WaitForExit(2000)
}
