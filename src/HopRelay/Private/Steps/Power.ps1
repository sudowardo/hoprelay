function Get-HrPowerCfgAcValue {
    param([Parameter(Mandatory=$true)][AllowEmptyString()][string[]]$Lines, [Parameter(Mandatory=$true)][string]$SettingName)
    $matchesFound = @()
    foreach ($line in $Lines) {
        $m = [regex]::Matches($line, '0x[0-9a-fA-F]{8}')
        foreach ($match in $m) { $matchesFound += $match.Value }
    }
    if ($matchesFound.Count -eq 0) { return $null }
    if ($matchesFound.Count -eq 1) {
        throw "Could not parse AC power value for $SettingName from powercfg output: $($Lines -join ' | ')"
    }
    # In powercfg setting output the final two hex indexes are AC then DC; earlier values are range metadata.
    return [Convert]::ToUInt32($matchesFound[$matchesFound.Count - 2], 16)
}
function Get-HrPowerAcValueSet {
    [CmdletBinding()] param()
    $standby = Get-HrPowerCfgAcValue -Lines (Invoke-HrPowerCfg -ArgumentList @('/query','SCHEME_CURRENT','SUB_SLEEP','STANDBYIDLE')) -SettingName 'STANDBYIDLE'
    $lid = Get-HrPowerCfgAcValue -Lines (Invoke-HrPowerCfg -ArgumentList @('/query','SCHEME_CURRENT','SUB_BUTTONS','LIDACTION')) -SettingName 'LIDACTION'
    return @{ standbyAc = $standby; lidAc = $lid }
}
function Test-HrPowerStep {
    [CmdletBinding()] param([Parameter(Mandatory=$true)][hashtable]$Context)
    [void]$Context
    $values = Get-HrPowerAcValueSet
    $standbyCompliant = ($null -eq $values.standbyAc -or $values.standbyAc -eq 0)
    $lidCompliant = ($null -eq $values.lidAc -or $values.lidAc -eq 0)
    return ($standbyCompliant -and $lidCompliant)
}
function Set-HrPowerStep {
    [CmdletBinding()] param([Parameter(Mandatory=$true)][hashtable]$Context)
    [void]$Context
    $prior = Get-HrPowerAcValueSet
    if ($null -eq $prior.standbyAc) {
        Write-Warning 'Power setting STANDBYIDLE is not exposed by the current power scheme; skipped.'
    } else {
        Invoke-HrPowerCfg -ArgumentList @('/setacvalueindex','SCHEME_CURRENT','SUB_SLEEP','STANDBYIDLE','0') | Out-Null
    }
    if ($null -eq $prior.lidAc) {
        Write-Warning 'Power setting LIDACTION is not exposed by the current power scheme; skipped.'
    } else {
        Invoke-HrPowerCfg -ArgumentList @('/setacvalueindex','SCHEME_CURRENT','SUB_BUTTONS','LIDACTION','0') | Out-Null
    }
    Invoke-HrPowerCfg -ArgumentList @('/setactive','SCHEME_CURRENT') | Out-Null
    return $prior
}
function Undo-HrPowerStep {
    [CmdletBinding()] param([Parameter(Mandatory=$true)][hashtable]$Prior)
    foreach ($key in @('standbyAc','lidAc')) {
        if (-not $Prior.ContainsKey($key)) { throw "Power undo state is missing '$key'." }
    }
    if ($null -ne $Prior.standbyAc) {
        Invoke-HrPowerCfg -ArgumentList @('/setacvalueindex','SCHEME_CURRENT','SUB_SLEEP','STANDBYIDLE',([string]$Prior.standbyAc)) | Out-Null
    }
    if ($null -ne $Prior.lidAc) {
        Invoke-HrPowerCfg -ArgumentList @('/setacvalueindex','SCHEME_CURRENT','SUB_BUTTONS','LIDACTION',([string]$Prior.lidAc)) | Out-Null
    }
    Invoke-HrPowerCfg -ArgumentList @('/setactive','SCHEME_CURRENT') | Out-Null
}
