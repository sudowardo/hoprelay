function Export-HopRelaySshConfig {
    [CmdletBinding(SupportsShouldProcess=$true)]
    param(
        [string]$ConfigPath = (Join-Path $env:APPDATA 'HopRelay\config.json'),
        [string]$OutputDirectory = (Join-Path ([Environment]::GetFolderPath('UserProfile')) '.ssh\hoprelay.d')
    )
    $gateways = Import-HrConfig -Path $ConfigPath
    $results = @()
    foreach ($gateway in $gateways) {
        if (-not (Test-Path -LiteralPath $OutputDirectory)) {
            if ($PSCmdlet.ShouldProcess($OutputDirectory, 'Create SSH config include directory')) {
                New-Item -ItemType Directory -Path $OutputDirectory -Force | Out-Null
            }
        }
        $path = Join-Path $OutputDirectory ("$($gateway.name).conf")
        $content = ConvertTo-HrSshConfig -Gateway $gateway
        if ($PSCmdlet.ShouldProcess($path, 'Write HopRelay SSH config')) {
            Write-HrUtf8NoBomFile -Path $path -Content $content
        }
        $results += [pscustomobject]@{
            Gateway = $gateway.name
            Path = $path
            IncludeLine = 'Include hoprelay.d/*.conf'
        }
    }
    return $results
}
