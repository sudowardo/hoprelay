function Get-HrAdministratorsAuthorizedKeysPath {
    [CmdletBinding()] param()
    return (Join-Path $env:ProgramData 'ssh\administrators_authorized_keys')
}
function Get-HrFileSddl {
    [CmdletBinding()] param([Parameter(Mandatory=$true)][string]$Path)
    return (Get-Acl -LiteralPath $Path -ErrorAction Stop).Sddl
}
function Set-HrFileSddl {
    [CmdletBinding()] param(
        [Parameter(Mandatory=$true)][string]$Path,
        [Parameter(Mandatory=$true)][string]$Sddl
    )
    $acl = New-Object System.Security.AccessControl.FileSecurity
    $acl.SetSecurityDescriptorSddlForm($Sddl)
    Set-Acl -LiteralPath $Path -AclObject $acl -ErrorAction Stop
}
function Set-HrAdminOnlyAcl {
    [CmdletBinding()] param([Parameter(Mandatory=$true)][string]$Path)
    # /reset alone is not the final ACL; it gives inheritance:r a clean inherited-only baseline so stale explicit ACEs cannot survive.
    $resetOutput = & icacls.exe $Path /reset 2>&1
    if ($LASTEXITCODE -ne 0) { throw "icacls reset failed for '$Path' with exit code ${LASTEXITCODE}: $($resetOutput -join ' ')" }
    $output = & icacls.exe $Path /inheritance:r /grant '*S-1-5-32-544:F' /grant '*S-1-5-18:F' 2>&1
    if ($LASTEXITCODE -ne 0) { throw "icacls failed for '$Path' with exit code ${LASTEXITCODE}: $($output -join ' ')" }
}
function Test-HrAdminOnlyAcl {
    [CmdletBinding()] param([Parameter(Mandatory=$true)][string]$Path)
    $acl = Get-Acl -LiteralPath $Path -ErrorAction Stop
    if (-not $acl.AreAccessRulesProtected) { return $false }
    $allowedSids = @('S-1-5-32-544','S-1-5-18')
    $seen = @()
    foreach ($access in $acl.Access) {
        if ($access.AccessControlType -ne 'Allow' -or $access.FileSystemRights -ne [System.Security.AccessControl.FileSystemRights]::FullControl -or $access.IsInherited) { return $false }
        $sid = $null
        if ($access.IdentityReference -is [Security.Principal.SecurityIdentifier]) { $sid = $access.IdentityReference.Value }
        else {
            try { $sid = $access.IdentityReference.Translate([Security.Principal.SecurityIdentifier]).Value } catch { return $false }
        }
        if ($allowedSids -notcontains $sid) { return $false }
        $seen += $sid
    }
    foreach ($sid in $allowedSids) { if ($seen -notcontains $sid) { return $false } }
    return ($acl.Access.Count -eq 2)
}
function Split-HrPublicKey {
    param([Parameter(Mandatory=$true)][string]$PublicKey)
    $parts = $PublicKey.Trim() -split '\s+', 3
    return @{ Type = $parts[0]; Blob = $parts[1] }
}
function Test-HrAuthorizedKeyContent {
    param([string[]]$Lines,[string]$PublicKey)
    $needle = Split-HrPublicKey -PublicKey $PublicKey
    foreach ($line in @($Lines)) {
        if ([string]::IsNullOrWhiteSpace($line)) { continue }
        $parts = $line.Trim() -split '\s+', 3
        if ($parts.Count -ge 2 -and $parts[0] -ceq $needle.Type -and $parts[1] -ceq $needle.Blob) { return $true }
    }
    return $false
}
function Test-HrAuthorizedKeyStep {
    [CmdletBinding()] param([Parameter(Mandatory=$true)][hashtable]$Context)
    $path = Get-HrAdministratorsAuthorizedKeysPath
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { return $false }
    $lines = @([IO.File]::ReadAllLines($path))
    if (-not (Test-HrAuthorizedKeyContent -Lines $lines -PublicKey $Context.PublicKey)) { return $false }
    return (Test-HrAdminOnlyAcl -Path $path)
}
function Set-HrAuthorizedKeyStep {
    [CmdletBinding()] param([Parameter(Mandatory=$true)][hashtable]$Context)
    $trimmedKey = $Context.PublicKey.Trim()
    $path = Get-HrAdministratorsAuthorizedKeysPath
    $fileExisted = Test-Path -LiteralPath $path -PathType Leaf
    $sddl = $null
    if ($fileExisted) { $sddl = Get-HrFileSddl -Path $path }
    $lines = @()
    if ($fileExisted) { $lines = @([IO.File]::ReadAllLines($path)) }
    $keyWasPresent = Test-HrAuthorizedKeyContent -Lines $lines -PublicKey $trimmedKey
    if (-not $keyWasPresent) {
        $newLines = @($lines | Where-Object { $null -ne $_ })
        $newLines += $trimmedKey
        $directory = Split-Path -Parent $path
        if (-not (Test-Path -LiteralPath $directory)) { New-Item -ItemType Directory -Path $directory -Force -ErrorAction Stop | Out-Null }
        Write-HrUtf8NoBomFile -Path $path -Content (($newLines -join "`r`n") + "`r`n")
    }
    Set-HrAdminOnlyAcl -Path $path
    $addedKeys = @()
    if (-not $keyWasPresent) { $addedKeys += $trimmedKey }
    return @{
        fileExisted   = $fileExisted
        sddl          = $sddl
        keyWasPresent = $keyWasPresent
        publicKey     = $trimmedKey
        addedKeys     = $addedKeys
    }
}
function Undo-HrAuthorizedKeyStep {
    [CmdletBinding()] param([Parameter(Mandatory=$true)][hashtable]$Prior)
    $path = Get-HrAdministratorsAuthorizedKeysPath
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { return }
    $keysToRemove = @()
    if ($Prior.ContainsKey('addedKeys') -and $null -ne $Prior.addedKeys) {
        $keysToRemove = @($Prior.addedKeys | Where-Object { -not [string]::IsNullOrWhiteSpace([string]$_) })
    }
    else {
        $publicKey = $Prior.publicKey
        if ([string]::IsNullOrEmpty($publicKey)) { throw 'AuthorizedKey undo state is missing publicKey.' }
        if (-not ($Prior.ContainsKey('keyWasPresent') -and $Prior.keyWasPresent)) {
            $keysToRemove = @($publicKey)
        }
    }
    if ($keysToRemove.Count -eq 0) {
        if ($Prior.fileExisted -and -not [string]::IsNullOrEmpty($Prior.sddl)) { Set-HrFileSddl -Path $path -Sddl $Prior.sddl }
        return
    }
    $needles = @($keysToRemove | ForEach-Object { Split-HrPublicKey -PublicKey ([string]$_) })
    $remaining = @()
    foreach ($line in @([IO.File]::ReadAllLines($path))) {
        $parts = $line.Trim() -split '\s+', 3
        $isOurs = $false
        if ($parts.Count -ge 2) {
            foreach ($needle in $needles) {
                if ($parts[0] -ceq $needle.Type -and $parts[1] -ceq $needle.Blob) {
                    $isOurs = $true
                    break
                }
            }
        }
        if (-not $isOurs) { $remaining += $line }
    }
    if ($remaining.Count -eq 0 -and -not $Prior.fileExisted) {
        Remove-Item -LiteralPath $path -Force -ErrorAction Stop
        return
    }
    $ending = ''
    if ($remaining.Count -gt 0) { $ending = "`r`n" }
    Write-HrUtf8NoBomFile -Path $path -Content ((@($remaining) -join "`r`n") + $ending)
    if ($Prior.fileExisted -and -not [string]::IsNullOrEmpty($Prior.sddl)) { Set-HrFileSddl -Path $path -Sddl $Prior.sddl }
}
