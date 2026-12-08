function Read-HrPrompt {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory=$true)][string]$Id,
        [Parameter(Mandatory=$true)][string]$Message,
        [string]$Default,
        [string]$Pattern,
        [string]$PatternHint,
        [scriptblock]$Validate,
        [switch]$Required
    )
    [void]$Id
    while ($true) {
        $promptText = $Message
        if (-not [string]::IsNullOrEmpty($Default)) { $promptText = "$Message [$Default]" }
        $answer = Read-Host -Prompt $promptText
        if ([string]::IsNullOrWhiteSpace($answer)) {
            if (-not [string]::IsNullOrEmpty($Default)) { $answer = $Default }
            elseif (-not $Required) { return '' }
        }
        if ([string]::IsNullOrWhiteSpace($answer) -and $Required) {
            Write-Warning 'A value is required.'
            continue
        }
        if (-not [string]::IsNullOrEmpty($Pattern) -and $answer -cnotmatch $Pattern) {
            $hint = if ([string]::IsNullOrEmpty($PatternHint)) { "Enter a value matching '$Pattern'." } else { $PatternHint }
            Write-Warning $hint
            continue
        }
        if ($null -ne $Validate -and -not (& $Validate $answer)) {
            $hint = if ([string]::IsNullOrEmpty($PatternHint)) { 'Enter a valid value.' } else { $PatternHint }
            Write-Warning $hint
            continue
        }
        return $answer
    }
}
