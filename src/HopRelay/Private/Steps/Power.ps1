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
function Get-HrActivePowerSchemeGuid {
    [CmdletBinding()] param()
    $lines = Invoke-HrPowerCfg -ArgumentList @('/getactivescheme')
    foreach ($line in @($lines)) {
        $m = [regex]::Match([string]$line, '[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}')
        if ($m.Success) { return $m.Value }
    }
    throw "Could not parse active power scheme GUID from powercfg /getactivescheme output: $($lines -join ' | ')"
}
function Get-HrPowerAcValueSet {
    [CmdletBinding()]
    param([string]$SchemeGuid = 'SCHEME_CURRENT')
    $standby = Get-HrPowerCfgAcValue -Lines (Invoke-HrPowerCfg -ArgumentList @('/query',$SchemeGuid,'SUB_SLEEP','STANDBYIDLE')) -SettingName 'STANDBYIDLE'
    $lid = Get-HrPowerCfgAcValue -Lines (Invoke-HrPowerCfg -ArgumentList @('/query',$SchemeGuid,'SUB_BUTTONS','LIDACTION')) -SettingName 'LIDACTION'
    return @{ standbyAc = $standby; lidAc = $lid }
}
function Test-HrPowerStep {
    [CmdletBinding()] param([Parameter(Mandatory=$true)][hashtable]$Context)
    [void]$Context
    $values = Get-HrPowerAcValueSet
    $standbyCompliant = ($null -eq $values.standbyAc -or $values.standbyAc -eq 0)
    $lidCompliant = ($null -eq $values.lidAc -or $values.lidAc -eq 0)
    if ($standbyCompliant -and $lidCompliant) {
        if ($null -eq $values.standbyAc) {
            Write-Warning 'Power setting STANDBYIDLE is not exposed by the current power scheme; keep-awake cannot enforce sleep timeout.'
        }
        if ($null -eq $values.lidAc) {
            Write-Warning 'Power setting LIDACTION is not exposed by the current power scheme; keep-awake cannot enforce lid-close action.'
        }
    }
    return ($standbyCompliant -and $lidCompliant)
}
function Set-HrPowerStep {
    [CmdletBinding()] param([Parameter(Mandatory=$true)][hashtable]$Context)
    [void]$Context
    $schemeGuid = Get-HrActivePowerSchemeGuid
    $values = Get-HrPowerAcValueSet -SchemeGuid $schemeGuid
    $prior = @{
        schemeGuid = $schemeGuid
        standbyAc  = $values.standbyAc
        lidAc      = $values.lidAc
    }
    if ($null -eq $prior.standbyAc) {
        Write-Warning 'Power setting STANDBYIDLE is not exposed by the current power scheme; skipped.'
    } else {
        Invoke-HrPowerCfg -ArgumentList @('/setacvalueindex',$schemeGuid,'SUB_SLEEP','STANDBYIDLE','0') | Out-Null
    }
    if ($null -eq $prior.lidAc) {
        Write-Warning 'Power setting LIDACTION is not exposed by the current power scheme; skipped.'
    } else {
        Invoke-HrPowerCfg -ArgumentList @('/setacvalueindex',$schemeGuid,'SUB_BUTTONS','LIDACTION','0') | Out-Null
    }
    Invoke-HrPowerCfg -ArgumentList @('/setactive',$schemeGuid) | Out-Null
    return $prior
}
function Undo-HrPowerStep {
    [CmdletBinding()] param([Parameter(Mandatory=$true)][hashtable]$Prior)
    foreach ($key in @('standbyAc','lidAc')) {
        if (-not $Prior.ContainsKey($key)) { throw "Power undo state is missing '$key'." }
    }
    $scheme = 'SCHEME_CURRENT'
    if ($Prior.ContainsKey('schemeGuid') -and -not [string]::IsNullOrEmpty([string]$Prior.schemeGuid)) {
        $scheme = [string]$Prior.schemeGuid
    }
    if ($null -ne $Prior.standbyAc) {
        Invoke-HrPowerCfg -ArgumentList @('/setacvalueindex',$scheme,'SUB_SLEEP','STANDBYIDLE',([string]$Prior.standbyAc)) | Out-Null
    }
    if ($null -ne $Prior.lidAc) {
        Invoke-HrPowerCfg -ArgumentList @('/setacvalueindex',$scheme,'SUB_BUTTONS','LIDACTION',([string]$Prior.lidAc)) | Out-Null
    }
    if ($scheme -eq 'SCHEME_CURRENT') {
        Invoke-HrPowerCfg -ArgumentList @('/setactive','SCHEME_CURRENT') | Out-Null
    }
    else {
        $activeScheme = Get-HrActivePowerSchemeGuid
        if ($activeScheme -ieq $scheme) {
            Invoke-HrPowerCfg -ArgumentList @('/setactive',$scheme) | Out-Null
        }
    }
}
