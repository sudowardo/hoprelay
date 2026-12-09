<#
.SYNOPSIS
Removes the HopRelay-managed domain block from the Windows hosts file.

.DESCRIPTION
Removes only the lines delimited by "# BEGIN HopRelay managed hosts" and
"# END HopRelay managed hosts" from the hosts file, preserving all other entries.

.PARAMETER HostsPath
Path to the hosts file. Defaults to %SystemRoot%\System32\drivers\etc\hosts.

.EXAMPLE
Clear-HopRelayHostsFile

.EXAMPLE
Clear-HopRelayHostsFile -WhatIf
#>
function Clear-HopRelayHostsFile {
    [CmdletBinding(SupportsShouldProcess=$true)]
    param(
        [string]$HostsPath = (Get-HrDefaultHostsPath)
    )
    $ErrorActionPreference = 'Stop'
    if (-not (Test-Path -LiteralPath $HostsPath -PathType Leaf)) {
        return [pscustomobject]@{
            HostsPath = $HostsPath
            Changed = $false
            Current = @()
        }
    }
    $existingContent = [IO.File]::ReadAllText($HostsPath)
    $updatedContent = Update-HrHostsContent -Content $existingContent -Entries @()
    $changed = ($updatedContent -ne $existingContent)
    if ($changed -and $PSCmdlet.ShouldProcess($HostsPath, 'Remove HopRelay managed hosts entries')) {
        $encoding = New-Object System.Text.UTF8Encoding $false
        [IO.File]::WriteAllText($HostsPath, $updatedContent, $encoding)
    }
    return [pscustomobject]@{
        HostsPath = $HostsPath
        Changed = $changed
        Current = @()
    }
}
