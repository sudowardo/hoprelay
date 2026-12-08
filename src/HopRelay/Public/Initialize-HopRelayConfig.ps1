<#
.SYNOPSIS
Interactively creates a HopRelay client configuration and exports its SSH include files.

.DESCRIPTION
Prompts for gateway, optional SOCKS proxy, optional VPN adapter pattern, and target
settings, optionally generates an ed25519 SSH key pair, validates and writes the
HopRelay configuration JSON atomically, and exports OpenSSH include files.

.PARAMETER ConfigPath
Path to write the HopRelay client configuration JSON file. Defaults to %APPDATA%\HopRelay\config.json.

.PARAMETER OutputDirectory
Directory where generated gateway .conf files are written. Defaults to ~/.ssh/hoprelay.d.

.PARAMETER GatewayPort
TCP port on which the gateway OpenSSH server listens. Defaults to 22.

.PARAMETER Force
Overwrites an existing configuration file at ConfigPath.

.EXAMPLE
Initialize-HopRelayConfig

.EXAMPLE
Initialize-HopRelayConfig -GatewayPort 2222 -Force
#>
function Initialize-HopRelayConfig {
    [CmdletBinding(SupportsShouldProcess=$true)]
    param(
        [string]$ConfigPath = (Join-Path $env:APPDATA 'HopRelay\config.json'),
        [string]$OutputDirectory = (Join-Path ([Environment]::GetFolderPath('UserProfile')) '.ssh\hoprelay.d'),
        [ValidateRange(1,65535)][int]$GatewayPort = 22,
        [switch]$Force
    )
    $ErrorActionPreference = 'Stop'
    if ((Test-Path -LiteralPath $ConfigPath -PathType Leaf) -and -not $Force) {
        throw "HopRelay config already exists at '$ConfigPath'. Edit that file or re-run Initialize-HopRelayConfig with -Force to overwrite it."
    }

    $gatewayName = Read-HrPrompt -Id 'gatewayName' -Message 'Alias for the gateway' -Default 'gateway' -Validate { param($v) Test-HrAliasName -Value $v } -PatternHint 'Use lowercase letters, digits, and hyphens; start with a letter or digit.'
    $gatewayHost = Read-HrPrompt -Id 'gatewayHost' -Message 'IP address or hostname of the gateway machine' -Validate { param($v) Test-HrHostValue -Value $v } -PatternHint "Enter a host without whitespace or control characters, and not starting with '-'." -Required
    $gatewayUser = Read-HrPrompt -Id 'gatewayUser' -Message 'Windows account on the gateway (run whoami on the gateway, e.g. DOMAIN\user)' -Validate { param($v) Test-HrUserValue -Value $v } -PatternHint "Enter a user name without whitespace or control characters, and not starting with '-'." -Required
    $identityFile = Read-HrPrompt -Id 'identityFile' -Message 'Private key path on this client' -Default '~/.ssh/hoprelay_ed25519' -Validate { param($v) Test-HrIdentityFileValue -Value $v } -PatternHint 'Enter a path without control characters or double quotes.'
    $expandedIdentityFile = Expand-HrHomePath -Path $identityFile

    if (-not (Test-Path -LiteralPath $expandedIdentityFile -PathType Leaf)) {
        $generateKey = Read-HrPrompt -Id 'generateKey' -Message "Private key not found at '$expandedIdentityFile'. Generate a new ed25519 key pair now?" -Default 'y' -Pattern '^[yYnN]$' -PatternHint 'Enter y or n.'
        if ($generateKey -ieq 'y') {
            if ($PSCmdlet.ShouldProcess($expandedIdentityFile, 'Generate ed25519 SSH key pair')) {
                Invoke-HrSshKeygen -Path $expandedIdentityFile
            }
        }
    }

    $socksPortAnswer = Read-HrPrompt -Id 'socksPort' -Message 'Port for the browser SOCKS proxy, or none to skip' -Default '1080' -Validate { param($v) ($v -ieq 'none') -or (Test-HrPortValue -Value $v -Min 1024 -Max 65535 -AllowString) } -PatternHint 'Enter a port number from 1024 through 65535, or none.'
    $vpnAdapterPattern = Read-HrPrompt -Id 'vpnAdapterPattern' -Message 'Optional Get-NetAdapter InterfaceDescription wildcard on the gateway, e.g. Fortinet*' -Validate { param($v) Test-HrVpnAdapterPattern -Value $v } -PatternHint 'Enter a valid adapter pattern using letters, digits, spaces, and . * ? () -, or leave blank.'

    $usedAliases = @{}
    $usedAliases[$gatewayName] = $true
    if ($socksPortAnswer -ine 'none') {
        $usedAliases["$gatewayName-socks"] = $true
    }

    $targets = @()
    while ($true) {
        $targetName = Read-HrPrompt -Id 'targetName' -Message 'Target alias (blank when finished)' -Validate { param($v) (Test-HrAliasName -Value $v) -and -not $usedAliases.ContainsKey($v) } -PatternHint 'Use a unique lowercase alias (letters, digits, and hyphens, starting with a letter or digit), or leave blank.'
        if ([string]::IsNullOrWhiteSpace($targetName)) { break }
        $usedAliases[$targetName] = $true
        $targetHost = Read-HrPrompt -Id 'targetHost' -Message 'IP address or hostname of the target' -Validate { param($v) Test-HrHostValue -Value $v } -PatternHint "Enter a host without whitespace or control characters, and not starting with '-'." -Required
        $targetUser = Read-HrPrompt -Id 'targetUser' -Message 'Optional user name on the target' -Validate { param($v) Test-HrUserValue -Value $v } -PatternHint "Enter a user name without whitespace or control characters, and not starting with '-', or leave blank."
        $targetPortAnswer = Read-HrPrompt -Id 'targetPort' -Message 'SSH port on the target' -Default '22' -Validate { param($v) Test-HrPortValue -Value $v -Min 1 -Max 65535 -AllowString } -PatternHint 'Enter a port number from 1 through 65535.'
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
        port = $GatewayPort
        user = $gatewayUser
        identityFile = $identityFile
    }
    if ($socksPortAnswer -ine 'none') { $gatewayConfig['socksPort'] = [int]$socksPortAnswer }
    if (-not [string]::IsNullOrWhiteSpace($vpnAdapterPattern)) { $gatewayConfig['vpnAdapterPattern'] = $vpnAdapterPattern }
    if ($targets.Count -gt 0) { $gatewayConfig['targets'] = $targets }
    $configObject = [ordered]@{
        schemaVersion = 1
        gateways = @($gatewayConfig)
    }

    $writeConfig = $PSCmdlet.ShouldProcess($ConfigPath, 'Write HopRelay client configuration')
    $generatedFiles = @()
    if ($writeConfig) {
        $saveResult = Save-HrConfig -ConfigObject $configObject -ConfigPath $ConfigPath -OutputDirectory $OutputDirectory
        $generatedFiles = @($saveResult.GeneratedFiles)
    }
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
