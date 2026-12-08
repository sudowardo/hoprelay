<#
.SYNOPSIS
Configures a Windows machine as an OpenSSH jump gateway for HopRelay.

.DESCRIPTION
Enables and starts the sshd service, creates a host firewall rule scoped to a single
client IPv4 address, authorizes the client public key for administrators, optionally
configures AC power settings to keep the gateway awake, and records rollback state.

.PARAMETER AllowedClientAddress
IPv4 address of the client allowed to reach the gateway OpenSSH port.

.PARAMETER PublicKey
Single-line OpenSSH public key string to authorize on the gateway.

.PARAMETER PublicKeyPath
Path to a file containing a single OpenSSH public key line to authorize on the gateway.

.PARAMETER SshPort
TCP port opened in the Windows Firewall rule for sshd. Defaults to 22.

.PARAMETER KeepAwake
Disables AC sleep and lid-close sleep while recording prior values for rollback.

.EXAMPLE
Install-HopRelayGateway -AllowedClientAddress 192.0.2.20 -PublicKeyPath C:\Users\alice\hoprelay_ed25519.pub -KeepAwake

.EXAMPLE
Install-HopRelayGateway -AllowedClientAddress 192.0.2.20 -PublicKey 'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIExampleKey alice@example.com' -WhatIf
#>
function Install-HopRelayGateway {
    [CmdletBinding(SupportsShouldProcess=$true)]
    param(
        [Parameter(Mandatory=$true)][string]$AllowedClientAddress,
        [Parameter(Mandatory=$true,ParameterSetName='Key')][string]$PublicKey,
        [Parameter(Mandatory=$true,ParameterSetName='KeyPath')][string]$PublicKeyPath,
        [ValidateRange(1,65535)][int]$SshPort = 22,
        [switch]$KeepAwake
    )
    $ErrorActionPreference = 'Stop'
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
    if (-not (Test-HrPublicKeyLine -PublicKey $PublicKey)) {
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
        $existing = Get-Content -LiteralPath $statePath -Raw -ErrorAction Stop | ConvertFrom-Json
        if ($existing.schemaVersion -ne 1) { throw "Unsupported HopRelay state schemaVersion '$($existing.schemaVersion)' in $statePath." }
        $state.steps = @($existing.steps)
    }

    $results = @()
    foreach ($stepName in $stepNames) {
        $testCommand = Get-Command "Test-Hr${stepName}Step" -ErrorAction Stop
        $setCommand = Get-Command "Set-Hr${stepName}Step" -ErrorAction Stop
        try {
            $already = & $testCommand -Context $context
        }
        catch {
            $isUnauthorized = ($_.Exception -is [System.UnauthorizedAccessException]) -or ($null -ne $_.Exception.InnerException -and $_.Exception.InnerException -is [System.UnauthorizedAccessException])
            if ($WhatIfPreference -and $stepName -eq 'AuthorizedKey' -and $isUnauthorized) {
                Write-Warning "Unable to inspect administrators_authorized_keys without elevation during -WhatIf: $($_.Exception.Message). Assuming step would apply."
                $already = $false
            }
            else {
                throw
            }
        }
        if ($already) {
            if ($stepName -eq 'Sshd' -and $SshPort -ne 22 -and -not (Test-HrSshdConfiguredPort -SshPort $SshPort)) {
                Write-Warning "SshPort is set to $SshPort, but sshd_config does not appear to configure 'Port $SshPort'. Ensure sshd is configured to listen on port $SshPort and restarted."
            }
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
        elseif ($stepName -eq 'AuthorizedKey') {
            $newKeyWasPresent = ($prior.ContainsKey('keyWasPresent') -and [bool]$prior.keyWasPresent)
            $newKey = if ($prior.ContainsKey('publicKey')) { [string]$prior.publicKey } else { $null }
            if (-not $newKeyWasPresent -and -not [string]::IsNullOrEmpty($newKey)) {
                $existingPrior = ConvertTo-HrHashtable -InputObject $existingEntry[0].prior
                $mergedAdded = @()
                if ($existingPrior.ContainsKey('addedKeys') -and $null -ne $existingPrior.addedKeys) {
                    $mergedAdded = @($existingPrior.addedKeys | Where-Object { -not [string]::IsNullOrWhiteSpace([string]$_) })
                }
                elseif (-not ($existingPrior.ContainsKey('keyWasPresent') -and [bool]$existingPrior.keyWasPresent) -and $existingPrior.ContainsKey('publicKey') -and -not [string]::IsNullOrEmpty([string]$existingPrior.publicKey)) {
                    $mergedAdded = @([string]$existingPrior.publicKey)
                }
                if (-not (Test-HrAuthorizedKeyContent -Lines $mergedAdded -PublicKey $newKey)) {
                    $mergedAdded += $newKey
                }
                $existingPrior['addedKeys'] = @($mergedAdded)
                $existingEntry[0].prior = $existingPrior
            }
        }
        # Re-running after drift must not overwrite the original baseline needed for rollback.
        Save-HrStateFile -Path $statePath -State $state
        $results += [pscustomobject]@{ Step = $stepName; Status = 'Applied' }
    }
    return $results
}
