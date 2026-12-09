$script:HrHostsBeginMarker = '# BEGIN HopRelay managed hosts'
$script:HrHostsEndMarker = '# END HopRelay managed hosts'

function Get-HrDefaultHostsPath {
    [CmdletBinding()]
    param()
    $root = if (-not [string]::IsNullOrEmpty($env:SystemRoot)) { $env:SystemRoot } else { 'C:\Windows' }
    return (Join-Path $root 'System32\drivers\etc\hosts')
}

function Get-HrDesiredHostEntry {
    [CmdletBinding()]
    param(
        [AllowEmptyCollection()][object[]]$Gateways = @()
    )
    $seen = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
    $entries = @()
    foreach ($gateway in @($Gateways)) {
        if ($null -eq $gateway) { continue }
        foreach ($target in @($gateway.targets)) {
            if ($null -eq $target) { continue }
            $hasMapHost = (@($target.PSObject.Properties.Name) -contains 'mapHost') -and ($target.mapHost -eq $true)
            if (-not $hasMapHost) { continue }
            $ip = if ((@($target.PSObject.Properties.Name) -contains 'bindAddress') -and -not [string]::IsNullOrWhiteSpace([string]$target.bindAddress)) {
                [string]$target.bindAddress
            } else {
                '127.0.0.1'
            }
            $hostname = if ((@($target.PSObject.Properties.Name) -contains 'localHostname') -and -not [string]::IsNullOrWhiteSpace([string]$target.localHostname)) {
                [string]$target.localHostname
            } else {
                [string]$target.host
            }
            if ([string]::IsNullOrWhiteSpace($hostname)) { continue }
            if ($seen.Add($hostname)) {
                $entries += [pscustomobject]@{
                    ip = $ip
                    hostname = $hostname
                }
            }
        }
    }
    return @($entries | Sort-Object -Property @{ Expression = { $_.hostname.ToLowerInvariant() } })
}

function Get-HrManagedHostEntry {
    [CmdletBinding()]
    param(
        [AllowEmptyString()][string]$Content = ''
    )
    $lines = $Content -split "\r?\n"
    $inBlock = $false
    $entries = @()
    foreach ($line in $lines) {
        $trimmed = $line.Trim()
        if ($trimmed -eq $script:HrHostsBeginMarker) {
            $inBlock = $true
            continue
        }
        if ($trimmed -eq $script:HrHostsEndMarker) {
            $inBlock = $false
            continue
        }
        if (-not $inBlock) { continue }
        if ([string]::IsNullOrWhiteSpace($trimmed) -or $trimmed.StartsWith('#')) { continue }
        $tokens = $trimmed -split '\s+'
        if ($tokens.Count -ge 2) {
            $entries += [pscustomobject]@{
                ip = $tokens[0]
                hostname = $tokens[1]
            }
        }
    }
    return @($entries | Sort-Object -Property @{ Expression = { $_.hostname.ToLowerInvariant() } })
}

function Update-HrHostsContent {
    [CmdletBinding()]
    param(
        [AllowEmptyString()][string]$Content = '',
        [AllowEmptyCollection()][object[]]$Entries = @()
    )
    $newline = if ($Content.Contains("`r`n") -or [string]::IsNullOrEmpty($Content)) { "`r`n" } else { "`n" }
    $rawLines = if ([string]::IsNullOrEmpty($Content)) { @() } else { @($Content -split "\r?\n") }
    $kept = New-Object System.Collections.Generic.List[string]
    $inBlock = $false
    foreach ($line in $rawLines) {
        $trimmed = $line.Trim()
        if ($trimmed -eq $script:HrHostsBeginMarker) {
            $inBlock = $true
            continue
        }
        if ($trimmed -eq $script:HrHostsEndMarker) {
            $inBlock = $false
            continue
        }
        if (-not $inBlock) {
            $kept.Add($line)
        }
    }
    while ($kept.Count -gt 0 -and [string]::IsNullOrWhiteSpace($kept[$kept.Count - 1])) {
        $kept.RemoveAt($kept.Count - 1)
    }

    $sortedEntries = @($Entries | Where-Object { $null -ne $_ } | Sort-Object -Property @{ Expression = { ([string]$_.hostname).ToLowerInvariant() } })
    if ($sortedEntries.Count -gt 0) {
        if ($kept.Count -gt 0) {
            $kept.Add('')
        }
        $kept.Add($script:HrHostsBeginMarker)
        foreach ($entry in $sortedEntries) {
            $kept.Add("$($entry.ip) $($entry.hostname)")
        }
        $kept.Add($script:HrHostsEndMarker)
    }

    if ($kept.Count -eq 0) {
        return ''
    }
    return ($kept -join $newline) + $newline
}

function Test-HrHostEntryMatch {
    [CmdletBinding()]
    param(
        [AllowEmptyCollection()][object[]]$Desired = @(),
        [AllowEmptyCollection()][object[]]$Current = @()
    )
    $desiredList = @($Desired)
    $currentList = @($Current)
    if ($desiredList.Count -ne $currentList.Count) { return $false }
    for ($i = 0; $i -lt $desiredList.Count; $i++) {
        if ([string]$desiredList[$i].ip -ne [string]$currentList[$i].ip) { return $false }
        if (-not ([string]$desiredList[$i].hostname).Equals([string]$currentList[$i].hostname, [System.StringComparison]::OrdinalIgnoreCase)) {
            return $false
        }
    }
    return $true
}
