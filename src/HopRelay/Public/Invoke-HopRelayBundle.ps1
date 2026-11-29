function Invoke-HopRelayBundle {
    [CmdletBinding(SupportsShouldProcess=$true)]
    param(
        [Parameter(Mandatory=$true)][string]$BundlePath,
        [Parameter(Mandatory=$true)][ValidateSet('Install','Uninstall')][string]$Action
    )
    $bundleFile = Join-Path $BundlePath 'bundle.json'
    if (-not (Test-Path -LiteralPath $bundleFile -PathType Leaf)) {
        throw "HopRelay bundle file not found: $bundleFile"
    }
    try {
        $bundle = Get-Content -LiteralPath $bundleFile -Raw | ConvertFrom-Json -ErrorAction Stop
    }
    catch {
        throw "HopRelay bundle file '$bundleFile' is not valid JSON: $($_.Exception.Message)"
    }
    if ($null -eq $bundle -or $bundle.schemaVersion -ne 1) {
        throw "HopRelay bundle file '$bundleFile' must have schemaVersion 1."
    }
    if (-not $PSCmdlet.ShouldProcess($BundlePath, "Invoke HopRelay bundle $Action")) {
        return [pscustomobject]@{ Action=$Action; Steps=@(); HostKeyFingerprint=$null; HostKeyDetail=$null }
    }

    $steps = @()
    $hostKeyFingerprint = $null
    $hostKeyDetail = $null
    if ($Action -eq 'Install') {
        foreach ($property in @('allowedClientAddress','publicKey','sshPort')) {
            if ($null -eq $bundle.$property) { throw "HopRelay bundle file '$bundleFile' is missing required property '$property'." }
        }
        $installParams = @{
            AllowedClientAddress = [string]$bundle.allowedClientAddress
            PublicKey = [string]$bundle.publicKey
            SshPort = [int]$bundle.sshPort
        }
        if ($bundle.keepAwake -eq $true) { $installParams['KeepAwake'] = $true }
        $steps = @(Install-HopRelayGateway @installParams)
        $hostKeyFingerprint = Get-HrHostKeyFingerprint
        if ($null -eq $hostKeyFingerprint) {
            $hostKeyPath = Join-Path $env:ProgramData 'ssh\ssh_host_ed25519_key.pub'
            if (-not (Test-Path -LiteralPath $hostKeyPath -PathType Leaf)) {
                $hostKeyDetail = "The host key fingerprint could not be read because the host public key file was not found at '$hostKeyPath'."
            }
            elseif (@(Get-Command ssh-keygen -CommandType Application -ErrorAction SilentlyContinue).Count -eq 0) {
                $hostKeyDetail = 'The host key fingerprint could not be read because ssh-keygen was not found on PATH.'
            }
            else {
                $hostKeyDetail = "The host key fingerprint could not be read because ssh-keygen could not read '$hostKeyPath'."
            }
        }
    }
    else {
        $steps = @(Uninstall-HopRelayGateway)
    }

    return [pscustomobject]@{
        Action = $Action
        Steps = $steps
        HostKeyFingerprint = $hostKeyFingerprint
        HostKeyDetail = $hostKeyDetail
    }
}
