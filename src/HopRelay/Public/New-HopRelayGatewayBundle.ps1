function New-HopRelayGatewayBundle {
    [CmdletBinding(SupportsShouldProcess=$true)]
    param(
        [Parameter(Mandatory=$true)][string]$ClientAddress,
        [Parameter(Mandatory=$true)][string]$OutputPath,
        [string]$ConfigPath = (Join-Path $env:APPDATA 'HopRelay\config.json'),
        [string]$Gateway,
        [switch]$KeepAwake,
        [switch]$Force
    )
    $address = $null
    if (-not [System.Net.IPAddress]::TryParse($ClientAddress, [ref]$address) -or $address.AddressFamily -ne [System.Net.Sockets.AddressFamily]::InterNetwork) {
        throw "ClientAddress '$ClientAddress' is not a valid IPv4 address."
    }
    if (-not $OutputPath.EndsWith('.zip', [StringComparison]::OrdinalIgnoreCase)) {
        throw "OutputPath must end in .zip: $OutputPath"
    }
    if ((Test-Path -LiteralPath $OutputPath -PathType Leaf) -and -not $Force) {
        throw "Output file already exists at '$OutputPath'. Use -Force to overwrite it."
    }

    $gateways = @(Import-HrConfig -Path $ConfigPath)
    if ($Gateway) {
        $selected = @($gateways | Where-Object { $_.name -eq $Gateway })
        if ($selected.Count -eq 0) { throw "Unknown gateway '$Gateway'." }
        $gatewayConfig = $selected[0]
    }
    else {
        if ($gateways.Count -ne 1) { throw 'The config contains multiple gateways; specify -Gateway.' }
        $gatewayConfig = $gateways[0]
    }

    $publicKeyPath = (Expand-HrHomePath -Path $gatewayConfig.identityFile) + '.pub'
    if (-not (Test-Path -LiteralPath $publicKeyPath -PathType Leaf)) {
        throw "Public key file not found: $publicKeyPath"
    }
    $keyLines = @([IO.File]::ReadAllLines($publicKeyPath) | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
    if ($keyLines.Count -ne 1) { throw "Public key file '$publicKeyPath' must contain exactly one non-empty key line." }
    $publicKey = $keyLines[0].Trim()
    if (-not (Test-HrPublicKeyLine -PublicKey $publicKey)) {
        throw 'Public key file does not contain a valid OpenSSH public key line.'
    }

    $writeBundle = $PSCmdlet.ShouldProcess($OutputPath, 'Create HopRelay gateway bundle')
    if ($writeBundle) {
        $staging = Join-Path ([IO.Path]::GetTempPath()) ("HopRelayBundle-" + [guid]::NewGuid().ToString('N'))
        try {
            New-Item -ItemType Directory -Path $staging -Force | Out-Null
            $moduleBase = $MyInvocation.MyCommand.Module.ModuleBase
            $moduleDestination = Join-Path $staging 'HopRelay'
            New-Item -ItemType Directory -Path $moduleDestination -Force | Out-Null
            Copy-Item -Path (Join-Path $moduleBase '*') -Destination $moduleDestination -Recurse -Force
            $resourceDirectory = Join-Path $moduleBase 'Resources\Bundle'
            foreach ($resource in @(Get-ChildItem -LiteralPath $resourceDirectory -File)) {
                Copy-Item -LiteralPath $resource.FullName -Destination $staging -Force
            }
            $bundle = [ordered]@{
                schemaVersion = 1
                gatewayName = [string]$gatewayConfig.name
                allowedClientAddress = $address.ToString()
                publicKey = $publicKey
                sshPort = [int]$gatewayConfig.port
                keepAwake = [bool]$KeepAwake
            }
            Write-HrUtf8NoBomFile -Path (Join-Path $staging 'bundle.json') -Content (($bundle | ConvertTo-Json -Depth 5) + "`n")
            $outputParent = Split-Path -Parent $OutputPath
            if (-not [string]::IsNullOrEmpty($outputParent) -and -not (Test-Path -LiteralPath $outputParent)) {
                New-Item -ItemType Directory -Path $outputParent -Force | Out-Null
            }
            Compress-Archive -Path (Join-Path $staging '*') -DestinationPath $OutputPath -Force
        }
        finally {
            if (Test-Path -LiteralPath $staging) {
                Remove-Item -LiteralPath $staging -Recurse -Force
            }
        }
    }

    return [pscustomobject]@{
        Path = $OutputPath
        Gateway = [string]$gatewayConfig.name
        AllowedClientAddress = $address.ToString()
        KeepAwake = [bool]$KeepAwake
    }
}
