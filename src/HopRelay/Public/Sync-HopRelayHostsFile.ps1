<#
.SYNOPSIS
Synchronizes HopRelay-managed local domain entries in the Windows hosts file.

.DESCRIPTION
Updates only the lines delimited by "# BEGIN HopRelay managed hosts" and
"# END HopRelay managed hosts" in the hosts file, leaving every other line untouched.
If no service has mapHost enabled, removes the managed block cleanly.

.PARAMETER ConfigPath
Path to the HopRelay client configuration JSON file. Defaults to %APPDATA%\HopRelay\config.json.

.PARAMETER HostsPath
Path to the hosts file. Defaults to %SystemRoot%\System32\drivers\etc\hosts.

.EXAMPLE
Sync-HopRelayHostsFile

.EXAMPLE
Sync-HopRelayHostsFile -WhatIf
#>
function Sync-HopRelayHostsFile {
    [CmdletBinding(SupportsShouldProcess=$true)]
    param(
        [string]$ConfigPath = (Join-Path $env:APPDATA 'HopRelay\config.json'),
        [string]$HostsPath = (Get-HrDefaultHostsPath)
    )
    $ErrorActionPreference = 'Stop'
    $gateways = @(Import-HrConfig -Path $ConfigPath)
    $desired = @(Get-HrDesiredHostEntry -Gateways $gateways)
    $existingContent = if (Test-Path -LiteralPath $HostsPath -PathType Leaf) {
        [IO.File]::ReadAllText($HostsPath)
    } else {
        ''
    }
    $updatedContent = Update-HrHostsContent -Content $existingContent -Entries $desired
    $changed = ($updatedContent -ne $existingContent)
    if ($changed -and $PSCmdlet.ShouldProcess($HostsPath, "Synchronize $($desired.Count) HopRelay hosts entries")) {
        $parent = Split-Path -Parent $HostsPath
        if (-not [string]::IsNullOrEmpty($parent) -and -not (Test-Path -LiteralPath $parent)) {
            New-Item -ItemType Directory -Path $parent -Force | Out-Null
        }
        $encoding = New-Object System.Text.UTF8Encoding $false
        [IO.File]::WriteAllText($HostsPath, $updatedContent, $encoding)
    }
    return [pscustomobject]@{
        HostsPath = $HostsPath
        InSync = $true
        Changed = $changed
        Desired = @($desired)
        Current = @($desired)
    }
}
