<#
.SYNOPSIS
Reverts gateway changes previously applied by Install-HopRelayGateway.

.DESCRIPTION
Reads the recorded HopRelay gateway state file and rolls back each applied step in
reverse order, removing the state file once all steps have been reverted.

.EXAMPLE
Uninstall-HopRelayGateway -WhatIf

.EXAMPLE
Uninstall-HopRelayGateway
#>
function Uninstall-HopRelayGateway {
    [CmdletBinding(SupportsShouldProcess=$true)]
    param()
    $ErrorActionPreference = 'Stop'
    if (-not $WhatIfPreference -and -not (Test-HrIsAdministrator)) {
        throw 'Uninstall-HopRelayGateway must be run from an elevated PowerShell session.'
    }
    $statePath = Get-HrStatePath
    if (-not (Test-Path -LiteralPath $statePath -PathType Leaf)) {
        throw "Nothing to uninstall: HopRelay state file was not found at $statePath."
    }
    $state = Get-Content -LiteralPath $statePath -Raw -ErrorAction Stop | ConvertFrom-Json
    if ($state.schemaVersion -ne 1) { throw "Unsupported HopRelay state schemaVersion '$($state.schemaVersion)' in $statePath." }
    $steps = @($state.steps)
    $allowedSteps = @('Sshd','Firewall','AuthorizedKey','Power')
    foreach ($step in $steps) {
        $stepName = [string]$step.name
        if ($allowedSteps -notcontains $stepName) {
            throw "Unsupported HopRelay step '$stepName' in $statePath."
        }
    }
    $remainingSteps = New-Object System.Collections.Generic.List[object]
    foreach ($step in $steps) { $remainingSteps.Add($step) }
    $results = @()
    $allStepsReverted = $true
    for ($i = $steps.Count - 1; $i -ge 0; $i--) {
        $step = $steps[$i]
        $name = [string]$step.name
        if ($PSCmdlet.ShouldProcess($name, 'Revert HopRelay gateway step')) {
            $undoCommand = Get-Command "Undo-Hr${name}Step" -ErrorAction Stop
            $prior = ConvertTo-HrHashtable -InputObject $step.prior
            try { & $undoCommand -Prior $prior }
            catch { throw "HopRelay undo step '$name' failed: $($_.Exception.Message). State was preserved at $statePath." }
            $remainingSteps.RemoveAt($i)
            if ($remainingSteps.Count -gt 0) {
                Save-HrStateFile -Path $statePath -State @{ schemaVersion = 1; steps = @($remainingSteps.ToArray()) }
            }
            $results += [pscustomobject]@{ Step = $name; Status = 'Reverted' }
        }
        else {
            $allStepsReverted = $false
            $results += [pscustomobject]@{ Step = $name; Status = 'WouldRevert' }
        }
    }
    if (-not $WhatIfPreference -and $allStepsReverted -and $remainingSteps.Count -eq 0) {
        Remove-Item -LiteralPath $statePath -Force -ErrorAction Stop
        $directory = Split-Path -Parent $statePath
        if ((Test-Path -LiteralPath $directory) -and -not (Get-ChildItem -LiteralPath $directory -Force -ErrorAction Stop)) {
            Remove-Item -LiteralPath $directory -Force -ErrorAction Stop
        }
    }
    return $results
}
