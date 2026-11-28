function Test-HrTcpPort {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory=$true)][string]$HostName,
        [Parameter(Mandatory=$true)][int]$Port,
        [int]$TimeoutMilliseconds = 3000
    )
    $client = New-Object System.Net.Sockets.TcpClient
    try {
        $async = $client.BeginConnect($HostName, $Port, $null, $null)
        if (-not $async.AsyncWaitHandle.WaitOne($TimeoutMilliseconds, $false)) { return $false }
        $client.EndConnect($async)
        return $true
    }
    catch [System.Net.Sockets.SocketException] { return $false }
    catch [System.IO.IOException] { return $false }
    catch [System.ArgumentException] { return $false }
    catch [System.ObjectDisposedException] { return $false }
    finally {
        $client.Close()
    }
}
