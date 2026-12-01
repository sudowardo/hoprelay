function Wait-HrProcess {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory=$true)][psobject]$Process,
        [Parameter(Mandatory=$true)][int]$TimeoutMilliseconds
    )
    return [bool]$Process.WaitForExit($TimeoutMilliseconds)
}
