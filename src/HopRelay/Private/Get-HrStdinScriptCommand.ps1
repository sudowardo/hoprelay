function Get-HrStdinScriptTerminator {
    [CmdletBinding()]
    param()
    return '#HOPRELAY-END-OF-SCRIPT'
}

function ConvertTo-HrStdinScriptPayload {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory=$true)][string]$Script
    )
    $terminator = Get-HrStdinScriptTerminator
    foreach ($line in ($Script -split "\r?\n")) {
        if ($line.TrimEnd() -eq $terminator) {
            throw "The script contains the reserved terminator line '$terminator'."
        }
    }
    return $Script.TrimEnd("`r", "`n") + "`n" + $terminator + "`n"
}

function Get-HrStdinScriptCommand {
    [CmdletBinding()]
    param()
    # sshd runs remote commands through cmd.exe, whose command line is capped at 8191 characters, so only this
    # fixed stub travels on the command line and the real script is read from stdin.
    # The raw stdin stream is decoded here instead of going through [Console]::In, whose encoding can only be changed
    # when the process owns a console, which an sshd session without a terminal is not guaranteed to have.
    # Progress is switched off first: module autoloading emits a progress record that, with redirected streams,
    # lands on stderr as CLIXML around the real error message. -OutputFormat Text alone does not prevent that.
    # The stub reads lines until a terminator line instead of until end-of-input: on Windows OpenSSH Server the
    # remote process is never told that stdin ended once the payload is larger than about 4 KB, so waiting for
    # end-of-input hangs forever.
    $terminator = Get-HrStdinScriptTerminator
    $stub = '$ProgressPreference = ''SilentlyContinue''; $r = New-Object System.IO.StreamReader([Console]::OpenStandardInput(), (New-Object System.Text.UTF8Encoding $false)); $b = New-Object System.Text.StringBuilder; while ($null -ne ($l = $r.ReadLine()) -and $l -ne ''TERMINATOR'') { [void]$b.AppendLine($l) }; & ([scriptblock]::Create($b.ToString()))'
    $stub = $stub.Replace('TERMINATOR', $terminator)
    return "powershell -NoProfile -NonInteractive -OutputFormat Text -EncodedCommand $(ConvertTo-HrEncodedCommand -Script $stub)"
}
