function Test-HrJsonObject {
    param([AllowNull()]$Value)
    return ($null -ne $Value -and $Value -is [pscustomobject])
}

function Test-HrJsonInteger {
    param([AllowNull()]$Value)
    if ($null -eq $Value -or $Value -is [bool]) { return $false }
    $integerTypes = @([byte],[sbyte],[int16],[uint16],[int32],[uint32],[int64],[uint64])
    return ($integerTypes -contains $Value.GetType())
}

function Test-HrConfigString {
    param([AllowNull()]$Value)
    return ($Value -is [string] -and -not [string]::IsNullOrEmpty($Value))
}

function Test-HrAliasName {
    param([AllowNull()]$Value)
    return ((Test-HrConfigString -Value $Value) -and $Value -cmatch '^[a-z0-9][a-z0-9-]{0,62}$')
}

function Test-HrHostValue {
    param([AllowNull()]$Value)
    return ((Test-HrConfigString -Value $Value) -and $Value -notmatch '[\s\x00-\x1f\x7f]' -and -not $Value.StartsWith('-'))
}

function Test-HrUserValue {
    param([AllowNull()]$Value)
    return ((Test-HrConfigString -Value $Value) -and $Value -notmatch '[\s\x00-\x1f\x7f]' -and -not $Value.StartsWith('-'))
}

function Test-HrIdentityFileValue {
    param([AllowNull()]$Value)
    return ((Test-HrConfigString -Value $Value) -and $Value -notmatch '[\x00-\x1f\x7f"]')
}

function Test-HrVpnAdapterPattern {
    param([AllowNull()]$Value)
    return ((Test-HrConfigString -Value $Value) -and $Value -cmatch '^[\w .*?()\-]+$')
}

function Test-HrLoopbackAddress {
    param([AllowNull()]$Value)
    if (-not (Test-HrConfigString -Value $Value)) { return $false }
    if ($Value -cnotmatch '^\d{1,3}\.\d{1,3}\.\d{1,3}\.\d{1,3}$') { return $false }
    $parsed = $null
    if (-not [System.Net.IPAddress]::TryParse($Value, [ref]$parsed)) { return $false }
    if ($parsed.AddressFamily -ne [System.Net.Sockets.AddressFamily]::InterNetwork) { return $false }
    $bytes = $parsed.GetAddressBytes()
    if ($bytes[0] -ne 127) { return $false }
    if ($bytes[3] -eq 0 -or $bytes[3] -eq 255) { return $false }
    return $true
}

function Test-HrHostsDomain {
    param([AllowNull()]$Value)
    if (-not (Test-HrHostValue -Value $Value)) { return $false }
    if ($Value.Length -gt 253) { return $false }
    if ($Value.Equals('localhost', [System.StringComparison]::OrdinalIgnoreCase)) { return $false }
    $parsedIp = $null
    if (($Value -match '[.:]') -and [System.Net.IPAddress]::TryParse($Value, [ref]$parsedIp)) { return $false }
    return ($Value -cmatch '^[A-Za-z0-9]([A-Za-z0-9\-]*[A-Za-z0-9])?(\.[A-Za-z0-9]([A-Za-z0-9\-]*[A-Za-z0-9])?)*$')
}

function Test-HrPortValue {
    param(
        [AllowNull()]$Value,
        [int]$Min = 1,
        [int]$Max = 65535,
        [switch]$AllowString
    )
    if ($null -eq $Value) { return $false }
    $parsed = 0
    if ($AllowString -and $Value -is [string]) {
        if ($Value -cnotmatch '^[1-9]\d{0,4}$') { return $false }
        if (-not [int]::TryParse($Value, [ref]$parsed)) { return $false }
    }
    else {
        if (-not (Test-HrJsonInteger -Value $Value)) { return $false }
        if (-not [int]::TryParse([string]$Value, [ref]$parsed)) { return $false }
    }
    return ($parsed -ge $Min -and $parsed -le $Max)
}

function Get-HrValidatedHostPort {
    param(
        [Parameter(Mandatory=$true)][pscustomobject]$Entry,
        [Parameter(Mandatory=$true)][string]$Label,
        [Parameter(Mandatory=$true)][string[]]$AllowedProperties,
        [Parameter(Mandatory=$true)][AllowEmptyCollection()][hashtable]$Aliases,
        [Parameter(Mandatory=$true)][AllowEmptyCollection()][System.Collections.Generic.List[string]]$ValidationErrors,
        [switch]$RequireUserAndIdentity
    )
    foreach ($p in $Entry.PSObject.Properties.Name) {
        if ($AllowedProperties -notcontains $p) {
            $ValidationErrors.Add("Unknown property '$p' on $Label.")
        }
    }
    if (-not (Test-HrAliasName -Value $Entry.name)) {
        $ValidationErrors.Add("Invalid name for $Label; expected lowercase letters, digits, and hyphens, starting with a letter or digit.")
    }
    else {
        if ($Aliases.ContainsKey($Entry.name)) {
            $ValidationErrors.Add("Duplicate Host alias '$($Entry.name)'.")
        }
        else {
            $Aliases[$Entry.name] = $true
        }
    }
    if (-not (Test-HrHostValue -Value $Entry.host)) {
        $ValidationErrors.Add("Invalid host for $Label; host is required, cannot contain whitespace or control characters, and cannot start with '-'.")
    }
    if ($RequireUserAndIdentity) {
        if (-not (Test-HrUserValue -Value $Entry.user)) {
            $ValidationErrors.Add("Invalid user for $Label; user is required, cannot contain whitespace or control characters, and cannot start with '-'.")
        }
        if (-not (Test-HrIdentityFileValue -Value $Entry.identityFile)) {
            $ValidationErrors.Add("Invalid identityFile for $Label; identityFile is required and cannot contain control characters or double quotes.")
        }
    }
    else {
        if ($null -ne $Entry.user -and -not (Test-HrUserValue -Value $Entry.user)) {
            $ValidationErrors.Add("Invalid user for $Label; user cannot contain whitespace or control characters, and cannot start with '-'.")
        }
        if ($null -ne $Entry.identityFile -and -not (Test-HrIdentityFileValue -Value $Entry.identityFile)) {
            $ValidationErrors.Add("Invalid identityFile for $Label; identityFile cannot contain control characters or double quotes.")
        }
    }
    $port = 22
    if ($null -ne $Entry.port) {
        if (-not (Test-HrPortValue -Value $Entry.port -Min 1 -Max 65535)) {
            $ValidationErrors.Add("Invalid port for $Label; expected an integer from 1 through 65535.")
        }
        else {
            $port = [int]$Entry.port
        }
    }
    return $port
}
