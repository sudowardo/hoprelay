[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingWriteHost','',Justification='This interactive bundle console script uses console output as its user interface.')]
param([Parameter(Mandatory=$true)][ValidateSet('Install','Uninstall')][string]$Action)
$ErrorActionPreference = 'Stop'
$principal = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Start-Process -FilePath 'powershell.exe' -Verb RunAs -ArgumentList @('-NoProfile','-ExecutionPolicy','Bypass','-File',('"{0}"' -f $PSCommandPath),'-Action',$Action)
    exit
}
$failed = $false
try {
    Import-Module (Join-Path $PSScriptRoot 'HopRelay\HopRelay.psd1') -Force
    Invoke-HopRelayBundle -BundlePath $PSScriptRoot -Action $Action | Format-List | Out-String | Write-Host
}
catch {
    Write-Host "FAILED: $($_.Exception.Message)" -ForegroundColor Red
    $failed = $true
}
Read-Host 'Press Enter to close' | Out-Null
if ($failed) { exit 1 }
