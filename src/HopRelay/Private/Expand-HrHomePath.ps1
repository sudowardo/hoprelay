function Expand-HrHomePath {
    [CmdletBinding()]
    param([Parameter(Mandatory=$true)][string]$Path)
    if ($Path -eq '~') { return [Environment]::GetFolderPath('UserProfile') }
    if ($Path.StartsWith('~/') -or $Path.StartsWith('~\')) {
        return (Join-Path ([Environment]::GetFolderPath('UserProfile')) ($Path.Substring(2)))
    }
    return $Path
}
