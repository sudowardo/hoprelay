function Invoke-HrPowerCfg {
    [CmdletBinding()]
    param([Parameter(Mandatory=$true)][string[]]$ArgumentList)
    $output = & powercfg.exe @ArgumentList 2>&1
    if ($LASTEXITCODE -ne 0) {
        throw "powercfg $($ArgumentList -join ' ') failed with exit code ${LASTEXITCODE}: $($output -join [Environment]::NewLine)"
    }
    return @($output | ForEach-Object { [string]$_ })
}
