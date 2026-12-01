function Test-HrPublicKeyLine {
    [CmdletBinding()]
    param([Parameter(Mandatory=$true)][AllowEmptyString()][string]$PublicKey)
    $keyPattern = '^(ssh-ed25519|ssh-rsa|ecdsa-sha2-nistp(256|384|521)|sk-ssh-ed25519@openssh\.com|sk-ecdsa-sha2-nistp256@openssh\.com) [A-Za-z0-9+/=]+( .*)?$'
    return ($PublicKey -notmatch '[\r\n]' -and $PublicKey.Trim() -cmatch $keyPattern)
}
