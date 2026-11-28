[CmdletBinding()]
param(
    [string]$ToolsPath
)
if (-not $ToolsPath) { $ToolsPath = Join-Path (Split-Path -Parent $PSScriptRoot) '.tools' }
$ErrorActionPreference = 'Stop'
$required = @(
    @{ Name = 'Pester'; Version = '5.7.1' },
    @{ Name = 'PSScriptAnalyzer'; Version = '1.24.0' }
)
New-Item -ItemType Directory -Path $ToolsPath -Force | Out-Null
foreach ($module in $required) {
    $modulePath = Join-Path $ToolsPath (Join-Path $module.Name $module.Version)
    if (Test-Path -LiteralPath (Join-Path $modulePath ($module.Name + '.psd1'))) {
        Write-Output "$($module.Name) $($module.Version) is already present in $ToolsPath"
        continue
    }
    Save-Module -Name $module.Name -RequiredVersion $module.Version -Path $ToolsPath -Force
    if (-not (Test-Path -LiteralPath (Join-Path $modulePath ($module.Name + '.psd1')))) {
        throw "Save-Module did not produce the expected layout for $($module.Name) $($module.Version)."
    }
    Write-Output "Saved $($module.Name) $($module.Version) to $modulePath"
}
