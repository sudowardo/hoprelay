function Initialize-HopRelayConfig {
    [CmdletBinding(SupportsShouldProcess=$true)]
    param(
        [string]$ConfigPath = (Join-Path $env:APPDATA 'HopRelay\config.json'),
        [string]$OutputDirectory = (Join-Path ([Environment]::GetFolderPath('UserProfile')) '.ssh\hoprelay.d'),
        [switch]$Force
    )
    if ((Test-Path -LiteralPath $ConfigPath -PathType Leaf) -and -not $Force) {
        throw "HopRelay config already exists at '$ConfigPath'. Edit that file or re-run Initialize-HopRelayConfig with -Force to overwrite it."
    }

    $gatewayName = Read-HrPrompt -Id 'gatewayName' -Message 'Alias for the gateway' -Default 'gateway' -Pattern '^[a-z0-9][a-z0-9-]{0,62}$' -PatternHint 'Use lowercase letters, digits, and hyphens; start with a letter or digit.'
    $gatewayHost = Read-HrPrompt -Id 'gatewayHost' -Message 'IP address or hostname of the gateway machine' -Pattern '^\S+$' -PatternHint 'Enter a host without whitespace.' -Required
    $gatewayUser = Read-HrPrompt -Id 'gatewayUser' -Message 'Windows account on the gateway (run whoami on the gateway, e.g. DOMAIN\user)' -Pattern '^\S+$' -PatternHint 'Enter a user name without whitespace.' -Required
    $identityFile = Read-HrPrompt -Id 'identityFile' -Message 'Private key path on this client' -Default '~/.ssh/hoprelay_ed25519'
    $expandedIdentityFile = Expand-HrHomePath -Path $identityFile

    if (-not (Test-Path -LiteralPath $expandedIdentityFile -PathType Leaf)) {
        $generateKey = Read-HrPrompt -Id 'generateKey' -Message "Private key not found at '$expandedIdentityFile'. Generate a new ed25519 key pair now?" -Default 'y' -Pattern '^[yYnN]$' -PatternHint 'Enter y or n.'
        if ($generateKey -ieq 'y') {
            if ($PSCmdlet.ShouldProcess($expandedIdentityFile, 'Generate ed25519 SSH key pair')) {
                Invoke-HrSshKeygen -Path $expandedIdentityFile
            }
        }
    }

    $socksPortAnswer = Read-HrPrompt -Id 'socksPort' -Message 'Port for the browser SOCKS proxy, or none to skip' -Default '1080' -Pattern '^(none|\d{1,5})$' -PatternHint 'Enter a port number or none.'
    $vpnAdapterPattern = Read-HrPrompt -Id 'vpnAdapterPattern' -Message 'Optional Get-NetAdapter InterfaceDescription wildcard on the gateway, e.g. Fortinet*'

    $targets = @()
    while ($true) {
        $targetName = Read-HrPrompt -Id 'targetName' -Message 'Target alias (blank when finished)' -Pattern '^([a-z0-9][a-z0-9-]{0,62})?$' -PatternHint 'Use lowercase letters, digits, and hyphens, or leave blank.'
        if ([string]::IsNullOrWhiteSpace($targetName)) { break }
        $targetHost = Read-HrPrompt -Id 'targetHost' -Message 'IP address or hostname of the target' -Pattern '^\S+$' -PatternHint 'Enter a host without whitespace.' -Required
        $targetUser = Read-HrPrompt -Id 'targetUser' -Message 'Optional user name on the target'
        $targetPortAnswer = Read-HrPrompt -Id 'targetPort' -Message 'SSH port on the target' -Default '22' -Pattern '^\d{1,5}$' -PatternHint 'Enter a numeric port.'
        $target = [ordered]@{
            name = $targetName
            host = $targetHost
            port = [int]$targetPortAnswer
        }
        if (-not [string]::IsNullOrWhiteSpace($targetUser)) { $target['user'] = $targetUser }
        $targets += $target
    }

    $gatewayConfig = [ordered]@{
        name = $gatewayName
        host = $gatewayHost
        port = 22
        user = $gatewayUser
        identityFile = $identityFile
    }
    if ($socksPortAnswer -cne 'none') { $gatewayConfig['socksPort'] = [int]$socksPortAnswer }
    if (-not [string]::IsNullOrWhiteSpace($vpnAdapterPattern)) { $gatewayConfig['vpnAdapterPattern'] = $vpnAdapterPattern }
    if ($targets.Count -gt 0) { $gatewayConfig['targets'] = $targets }
    $configObject = [ordered]@{
        schemaVersion = 1
        gateways = @($gatewayConfig)
    }
    $json = $configObject | ConvertTo-Json -Depth 10

    $writeConfig = $PSCmdlet.ShouldProcess($ConfigPath, 'Write HopRelay client configuration')
    if ($writeConfig) {
        $parent = Split-Path -Parent $ConfigPath
        if (-not [string]::IsNullOrEmpty($parent) -and -not (Test-Path -LiteralPath $parent)) {
            New-Item -ItemType Directory -Path $parent -Force | Out-Null
        }
        $tmpPath = "$ConfigPath.tmp"
        Write-HrUtf8NoBomFile -Path $tmpPath -Content $json
        try {
            Import-HrConfig -Path $tmpPath | Out-Null
        }
        catch {
            Remove-Item -LiteralPath $tmpPath -Force -ErrorAction SilentlyContinue
            throw "Generated HopRelay config failed validation; the existing config was not replaced: $($_.Exception.Message)"
        }
        Move-Item -LiteralPath $tmpPath -Destination $ConfigPath -Force
    }

    $exportResults = @()
    if ($writeConfig) {
        $exportResults = @(Export-HopRelaySshConfig -ConfigPath $ConfigPath -OutputDirectory $OutputDirectory)
    }
    $generatedFiles = @($exportResults | ForEach-Object { $_.Path })
    $publicKeyPath = "$expandedIdentityFile.pub"
    $nextSteps = @(
        'Next steps:',
        "1. Add 'Include hoprelay.d/*.conf' at the TOP of ~/.ssh/config.",
        "2. Copy the public key '$publicKeyPath' to the gateway.",
        "3. On the gateway, run: Install-HopRelayGateway -AllowedClientAddress <this PC's IPv4> -PublicKeyPath <path to the .pub> -KeepAwake",
        '4. Run Test-HopRelay on this client.'
    ) -join "`n"
    Write-Information -MessageData $nextSteps -InformationAction Continue

    return [pscustomobject]@{
        ConfigPath = $ConfigPath
        PublicKeyPath = $publicKeyPath
        IncludeLine = 'Include hoprelay.d/*.conf'
        GeneratedFiles = $generatedFiles
    }
}
