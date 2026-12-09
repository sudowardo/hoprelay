function New-HrRemoteProbeScript {
    [CmdletBinding()]
    param(
        [AllowNull()][string]$VpnAdapterPattern,
        [AllowEmptyCollection()][object[]]$Targets = @(),
        [ValidateRange(1, [int]::MaxValue)][int]$TcpTimeoutMilliseconds = 3000
    )

    $escapeSingleQuoted = {
        param([AllowNull()][string]$Value)
        if ($null -eq $Value) { return '$null' }
        return "'" + ($Value -replace "'", "''") + "'"
    }

    $vpnLiteral = if ([string]::IsNullOrEmpty($VpnAdapterPattern)) { '$null' } else { & $escapeSingleQuoted $VpnAdapterPattern }
    $timeoutText = if (($TcpTimeoutMilliseconds % 1000) -eq 0) {
        "timeout after $([int]($TcpTimeoutMilliseconds / 1000)) s"
    } else {
        "timeout after $TcpTimeoutMilliseconds ms"
    }
    $timeoutTextLiteral = & $escapeSingleQuoted $timeoutText

    $targetLiterals = @(
        foreach ($target in @($Targets)) {
            $nameLiteral = & $escapeSingleQuoted ([string]$target.name)
            $probeHost = [string]$target.host
            $probePort = [int]$target.port
            if ((@($target.PSObject.Properties.Name) -contains 'viaBastion') -and $null -ne $target.viaBastion) {
                $probeHost = [string]$target.viaBastion.host
                $probePort = if ($null -ne $target.viaBastion.port) { [int]$target.viaBastion.port } else { 22 }
            }
            $hostLiteral = & $escapeSingleQuoted $probeHost
            "[ordered]@{ name = $nameLiteral; host = $hostLiteral; port = $probePort }"
        }
    )
    $targetsArrayLiteral = '@(' + ($targetLiterals -join ', ') + ')'

    $scriptLines = @(
        '$ErrorActionPreference = ''Stop'''
        '$ProgressPreference = ''SilentlyContinue'''
        "`$vpnPattern = $vpnLiteral"
        "`$tcpTimeoutMs = $TcpTimeoutMilliseconds"
        "`$timeoutText = $timeoutTextLiteral"
        "`$targetSpecs = $targetsArrayLiteral"
        '$result = [ordered]@{ vpnChecked = $false; vpnCount = $null; vpnError = $null; targets = @() }'
        'if (-not [string]::IsNullOrEmpty($vpnPattern)) {'
        '    $result.vpnChecked = $true'
        '    try {'
        '        $adapters = [System.Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces()'
        '        $matched = @($adapters | Where-Object { $_.OperationalStatus -eq ''Up'' -and $_.NetworkInterfaceType -ne ''Loopback'' -and $_.Description -like $vpnPattern })'
        '        $result.vpnCount = $matched.Count'
        '    }'
        '    catch {'
        '        $msg = $_.Exception.Message'
        '        if ([string]::IsNullOrEmpty($msg)) { $msg = [string]$_ }'
        '        $result.vpnError = $msg'
        '    }'
        '    if ($null -ne $result.vpnError -or $result.vpnCount -eq 0) {'
        '        $result | ConvertTo-Json -Compress -Depth 6'
        '        return'
        '    }'
        '}'
        '$targetResults = @()'
        '$tcpPending = @()'
        'foreach ($t in $targetSpecs) {'
        '    $entry = [ordered]@{ name = $t.name; dnsPassed = $false; dnsDetail = ''''; tcpPassed = $false; tcpDetail = '''' }'
        '    $parsedIp = $null'
        '    if (($t.host -match ''[.:]'') -and [System.Net.IPAddress]::TryParse($t.host, [ref]$parsedIp)) {'
        '        $entry.dnsPassed = $true'
        '        $entry.dnsDetail = ''IP literal'''
        '    }'
        '    else {'
        '        try {'
        '            $addresses = [System.Net.Dns]::GetHostAddresses($t.host)'
        '            $entry.dnsPassed = $true'
        '            $entry.dnsDetail = (@($addresses | ForEach-Object { $_.IPAddressToString }) -join '' '')'
        '        }'
        '        catch {'
        '            $msg = $_.Exception.Message'
        '            if ($_.Exception.InnerException -and -not [string]::IsNullOrEmpty($_.Exception.InnerException.Message)) { $msg = $_.Exception.InnerException.Message }'
        '            $entry.dnsPassed = $false'
        '            $entry.dnsDetail = $msg'
        '        }'
        '    }'
        '    $targetResults += $entry'
        '    if ($entry.dnsPassed) {'
        '        $tcpPending += [ordered]@{ entry = $entry; host = $t.host; port = [int]$t.port; client = $null; async = $null; done = $false }'
        '    }'
        '}'
        'if ($tcpPending.Count -gt 0) {'
        '    try {'
        '        foreach ($p in $tcpPending) {'
        '            try {'
        '                $ipObj = $null'
        '                if (($p.host -match '':'') -and [System.Net.IPAddress]::TryParse($p.host, [ref]$ipObj)) {'
        '                    $p.client = New-Object System.Net.Sockets.TcpClient($ipObj.AddressFamily)'
        '                }'
        '                else {'
        '                    $p.client = New-Object System.Net.Sockets.TcpClient'
        '                }'
        '                $p.async = $p.client.BeginConnect($p.host, $p.port, $null, $null)'
        '            }'
        '            catch {'
        '                $msg = $_.Exception.Message'
        '                if ($_.Exception.InnerException -and -not [string]::IsNullOrEmpty($_.Exception.InnerException.Message)) { $msg = $_.Exception.InnerException.Message }'
        '                $p.entry.tcpPassed = $false'
        '                $p.entry.tcpDetail = $msg'
        '                $p.done = $true'
        '            }'
        '        }'
        '        $stopwatch = [System.Diagnostics.Stopwatch]::StartNew()'
        '        foreach ($p in $tcpPending) {'
        '            if ($p.done) { continue }'
        '            $remaining = [int]($tcpTimeoutMs - $stopwatch.ElapsedMilliseconds)'
        '            if ($remaining -lt 0) { $remaining = 0 }'
        '            try {'
        '                if (-not $p.async.AsyncWaitHandle.WaitOne($remaining, $false)) {'
        '                    $p.entry.tcpPassed = $false'
        '                    $p.entry.tcpDetail = $timeoutText'
        '                }'
        '                else {'
        '                    $p.client.EndConnect($p.async)'
        '                    $p.entry.tcpPassed = $true'
        '                    $p.entry.tcpDetail = "$($p.host):$($p.port)"'
        '                }'
        '            }'
        '            catch {'
        '                $msg = $_.Exception.Message'
        '                if ($_.Exception.InnerException -and -not [string]::IsNullOrEmpty($_.Exception.InnerException.Message)) { $msg = $_.Exception.InnerException.Message }'
        '                $p.entry.tcpPassed = $false'
        '                $p.entry.tcpDetail = $msg'
        '            }'
        '            $p.done = $true'
        '        }'
        '    }'
        '    finally {'
        '        foreach ($p in $tcpPending) {'
        '            if ($null -ne $p.async) {'
        '                try { $p.async.AsyncWaitHandle.Close() } catch { $null = $_ }'
        '            }'
        '            if ($null -ne $p.client) {'
        '                try { $p.client.Close() } catch { $null = $_ }'
        '            }'
        '        }'
        '    }'
        '}'
        '$result.targets = @($targetResults)'
        '$result | ConvertTo-Json -Compress -Depth 6'
    )

    return ($scriptLines -join "`n")
}
