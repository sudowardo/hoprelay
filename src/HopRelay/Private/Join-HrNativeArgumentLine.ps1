function Join-HrNativeArgumentLine {
    [CmdletBinding()]
    param([Parameter(Mandatory=$true)][AllowEmptyCollection()][AllowEmptyString()][string[]]$Arguments)
    $quoted = foreach ($argument in $Arguments) {
        if ($null -eq $argument -or $argument -eq '') {
            '""'
            continue
        }
        if ($argument -notmatch '[\s"]') {
            $argument
            continue
        }
        $body = ''
        $backslashes = 0
        foreach ($char in $argument.ToCharArray()) {
            if ($char -eq '\') {
                $backslashes++
                continue
            }
            if ($char -eq '"') {
                $body += ('\' * ($backslashes * 2 + 1)) + '"'
            }
            else {
                if ($backslashes -gt 0) { $body += '\' * $backslashes }
                $body += [string]$char
            }
            $backslashes = 0
        }
        if ($backslashes -gt 0) { $body += '\' * ($backslashes * 2) }
        '"' + $body + '"'
    }
    return ($quoted -join ' ')
}
