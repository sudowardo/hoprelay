function Get-HrStatePath {
    [CmdletBinding()]
    param()
    return (Join-Path $env:ProgramData 'HopRelay\state.json')
}
