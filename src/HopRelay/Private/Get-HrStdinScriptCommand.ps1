function Get-HrStdinScriptCommand {
    [CmdletBinding()]
    param()
    # sshd runs remote commands through cmd.exe, whose command line is capped at 8191 characters, so only this
    # fixed stub travels on the command line and the real script is read from stdin.
    # The raw stdin stream is decoded here instead of going through [Console]::In, whose encoding can only be changed
    # when the process owns a console, which an sshd session without a terminal is not guaranteed to have.
    # Progress is switched off first: module autoloading emits a progress record that, with redirected streams,
    # lands on stderr as CLIXML around the real error message. -OutputFormat Text alone does not prevent that.
    $stub = '$ProgressPreference = ''SilentlyContinue''; & ([scriptblock]::Create((New-Object System.IO.StreamReader([Console]::OpenStandardInput(), (New-Object System.Text.UTF8Encoding $false))).ReadToEnd()))'
    return "powershell -NoProfile -NonInteractive -OutputFormat Text -EncodedCommand $(ConvertTo-HrEncodedCommand -Script $stub)"
}
