function Save-HrStateFile {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory=$true)][string]$Path,
        [Parameter(Mandatory=$true)]$State
    )
    $directory = Split-Path -Parent $Path
    if (-not [string]::IsNullOrEmpty($directory) -and -not (Test-Path -LiteralPath $directory)) {
        New-Item -ItemType Directory -Path $directory -Force -ErrorAction Stop | Out-Null
    }
    $tmpPath = "$Path.tmp"
    Write-HrUtf8NoBomFile -Path $tmpPath -Content (($State | ConvertTo-Json -Depth 10) + "`n")
    Move-Item -LiteralPath $tmpPath -Destination $Path -Force -ErrorAction Stop
}
