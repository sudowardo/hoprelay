function New-HrCheckResult {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory=$true)][string]$GatewayName,
        [AllowNull()]$TargetName,
        [Parameter(Mandatory=$true)][string]$Check,
        [Parameter(Mandatory=$true)][string]$Status,
        [AllowNull()]$Detail,
        [AllowNull()]$LikelyCause
    )
    [pscustomobject]@{
        PSTypeName = 'HopRelay.CheckResult'
        Gateway = $GatewayName
        Target = $TargetName
        Check = $Check
        Status = $Status
        Detail = $Detail
        LikelyCause = $LikelyCause
    }
}
