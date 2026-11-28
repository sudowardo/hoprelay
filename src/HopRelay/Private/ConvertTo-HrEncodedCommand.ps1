function ConvertTo-HrEncodedCommand {
    [CmdletBinding()]
    param([Parameter(Mandatory=$true)][string]$Script)
    return [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($Script))
}
