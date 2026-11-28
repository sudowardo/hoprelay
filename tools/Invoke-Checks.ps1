[CmdletBinding()]
param(
    [string]$RepositoryRoot
)
if (-not $RepositoryRoot) { $RepositoryRoot = Split-Path -Parent $PSScriptRoot }
$ErrorActionPreference = 'Stop'
$toolsPath = Join-Path $RepositoryRoot '.tools'
$pesterPath = Join-Path $toolsPath 'Pester\5.7.1\Pester.psd1'
$analyzerPath = Join-Path $toolsPath 'PSScriptAnalyzer\1.24.0\PSScriptAnalyzer.psd1'
if (-not (Test-Path -LiteralPath $pesterPath) -or -not (Test-Path -LiteralPath $analyzerPath)) {
    throw 'Repo-local tools are missing. Run tools/Install-DevTools.ps1 first.'
}
# Pester is imported before analysis: the analyzer resolves the Pester commands used in tools/ and
# would otherwise autoload a machine-wide Pester, whose assembly then blocks loading the pinned one.
Import-Module $pesterPath -Force
Import-Module $analyzerPath -Force
$settings = Join-Path $RepositoryRoot 'PSScriptAnalyzerSettings.psd1'
$analysis = @()
$analysisFiles = Get-ChildItem -Path (Join-Path $RepositoryRoot 'src'), (Join-Path $RepositoryRoot 'tools') -Recurse -File -Include '*.ps1','*.psm1','*.psd1'
foreach ($file in $analysisFiles) {
    $analysis += @(Invoke-ScriptAnalyzer -Path $file.FullName -Settings $settings)
}
$problems = @($analysis | Where-Object { $_.Severity -in @('Warning','Error') })
if ($problems.Count -gt 0) {
    $problems | Format-Table -AutoSize | Out-String | Write-Output
    throw "PSScriptAnalyzer reported $($problems.Count) warning/error diagnostic(s)."
}
Write-Output 'PSScriptAnalyzer: no warnings or errors.'

$config = New-PesterConfiguration
$config.Run.Path = Join-Path $RepositoryRoot 'tests\Unit'
$config.Run.Exit = $true
$config.Filter.ExcludeTag = @('Integration')
$config.Output.Verbosity = 'Detailed'
Invoke-Pester -Configuration $config
