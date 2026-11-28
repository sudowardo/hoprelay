function Uninstall-HopRelayGateway {
    [CmdletBinding(SupportsShouldProcess=$true)]
    param()
    if (-not $WhatIfPreference -and -not (Test-HrIsAdministrator)) {
        throw 'Uninstall-HopRelayGateway must be run from an elevated PowerShell session.'
    }
    $statePath = Get-HrStatePath
    if (-not (Test-Path -LiteralPath $statePath -PathType Leaf)) {
        throw "Nothing to uninstall: HopRelay state file was not found at $statePath."
    }
    $state = Get-Content -LiteralPath $statePath -Raw | ConvertFrom-Json
    if ($state.schemaVersion -ne 1) { throw "Unsupported HopRelay state schemaVersion '$($state.schemaVersion)' in $statePath." }
    $results = @()
    $allStepsReverted = $true
    $steps = @($state.steps)
    for ($i = $steps.Count - 1; $i -ge 0; $i--) {
        $step = $steps[$i]
        $name = [string]$step.name
        if ($PSCmdlet.ShouldProcess($name, 'Revert HopRelay gateway step')) {
            $undoCommand = Get-Command "Undo-Hr${name}Step" -ErrorAction Stop
            $prior = ConvertTo-HrHashtable -InputObject $step.prior
            try { & $undoCommand -Prior $prior }
            catch { throw "HopRelay undo step '$name' failed: $($_.Exception.Message). State was preserved at $statePath." }
            $results += [pscustomobject]@{ Step = $name; Status = 'Reverted' }
        }
        else {
            $allStepsReverted = $false
            $results += [pscustomobject]@{ Step = $name; Status = 'WouldRevert' }
        }
    }
    if (-not $WhatIfPreference -and $allStepsReverted) {
        Remove-Item -LiteralPath $statePath -Force
        $directory = Split-Path -Parent $statePath
        if ((Test-Path -LiteralPath $directory) -and -not (Get-ChildItem -LiteralPath $directory -Force)) {
            Remove-Item -LiteralPath $directory -Force
        }
    }
    return $results
}
