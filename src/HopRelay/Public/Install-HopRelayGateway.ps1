function Install-HopRelayGateway {
    [CmdletBinding(SupportsShouldProcess=$true)]
    param(
        [Parameter(Mandatory=$true)][string]$AllowedClientAddress,
        [Parameter(Mandatory=$true,ParameterSetName='Key')][string]$PublicKey,
        [Parameter(Mandatory=$true,ParameterSetName='KeyPath')][string]$PublicKeyPath,
        [ValidateRange(1,65535)][int]$SshPort = 22,
        [switch]$KeepAwake
    )
    $address = $null
    if (-not [System.Net.IPAddress]::TryParse($AllowedClientAddress, [ref]$address) -or $address.AddressFamily -ne [System.Net.Sockets.AddressFamily]::InterNetwork) {
        throw "AllowedClientAddress '$AllowedClientAddress' is not a valid IPv4 address."
    }
    if ($PSCmdlet.ParameterSetName -eq 'KeyPath') {
        if (-not (Test-Path -LiteralPath $PublicKeyPath -PathType Leaf)) { throw "Public key file not found: $PublicKeyPath" }
        $keyLines = @([IO.File]::ReadAllLines($PublicKeyPath) | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
        if ($keyLines.Count -ne 1) { throw "Public key file '$PublicKeyPath' must contain exactly one non-empty key line." }
        $PublicKey = $keyLines[0]
    }
    $keyPattern = '^(ssh-ed25519|ssh-rsa|ecdsa-sha2-nistp(256|384|521)|sk-ssh-ed25519@openssh\.com|sk-ecdsa-sha2-nistp256@openssh\.com) [A-Za-z0-9+/=]+( .*)?$'
    if ($PublicKey -match '[\r\n]' -or $PublicKey.Trim() -cnotmatch $keyPattern) {
        throw 'PublicKey must be a single OpenSSH public key line using an ssh-ed25519, ssh-rsa, ecdsa, or OpenSSH security-key type.'
    }

    if (-not $WhatIfPreference -and -not (Test-HrIsAdministrator)) {
        throw 'Install-HopRelayGateway must be run from an elevated PowerShell session.'
    }
    if ($null -eq (Get-HrSshdService)) {
        throw 'The sshd service does not exist. Install Windows OpenSSH Server first, then run Install-HopRelayGateway.'
    }

    $context = @{
        AllowedClientAddress = $address.ToString()
        PublicKey = $PublicKey.Trim()
        SshPort = $SshPort
        KeepAwake = [bool]$KeepAwake
    }
    $stepNames = @('Sshd','Firewall','AuthorizedKey')
    if ($KeepAwake) { $stepNames += 'Power' }

    $statePath = Get-HrStatePath
    $state = @{ schemaVersion = 1; steps = @() }
    if (Test-Path -LiteralPath $statePath -PathType Leaf) {
        $existing = Get-Content -LiteralPath $statePath -Raw | ConvertFrom-Json
        if ($existing.schemaVersion -ne 1) { throw "Unsupported HopRelay state schemaVersion '$($existing.schemaVersion)' in $statePath." }
        $state.steps = @($existing.steps)
    }

    $results = @()
    foreach ($stepName in $stepNames) {
        $testCommand = Get-Command "Test-Hr${stepName}Step"
        $setCommand = Get-Command "Set-Hr${stepName}Step"
        $already = & $testCommand -Context $context
        if ($already) {
            $results += [pscustomobject]@{ Step = $stepName; Status = 'AlreadyCompliant' }
            continue
        }
        if (-not $PSCmdlet.ShouldProcess($stepName, 'Apply HopRelay gateway step')) {
            $results += [pscustomobject]@{ Step = $stepName; Status = 'WouldApply' }
            continue
        }
        try {
            $prior = & $setCommand -Context $context
        }
        catch {
            throw "HopRelay step '$stepName' failed: $($_.Exception.Message). Run Uninstall-HopRelayGateway to roll back completed steps."
        }
        $existingEntry = @($state.steps | Where-Object { $_.name -eq $stepName } | Select-Object -First 1)
        if ($existingEntry.Count -eq 0) {
            $state.steps += [pscustomobject]@{ name = $stepName; prior = $prior }
        }
        # Re-running after drift must not overwrite the original baseline needed for rollback.
        $directory = Split-Path -Parent $statePath
        if (-not (Test-Path -LiteralPath $directory)) { New-Item -ItemType Directory -Path $directory -Force | Out-Null }
        Write-HrUtf8NoBomFile -Path $statePath -Content (($state | ConvertTo-Json -Depth 10) + "`n")
        $results += [pscustomobject]@{ Step = $stepName; Status = 'Applied' }
    }
    return $results
}
