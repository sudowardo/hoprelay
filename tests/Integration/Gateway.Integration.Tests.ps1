BeforeAll {
    Import-Module (Resolve-Path (Join-Path $PSScriptRoot '..\..\src\HopRelay\HopRelay.psd1')) -Force
    $script:canRun = ($env:HOPRELAY_INTEGRATION -eq '1')
    if ($script:canRun) {
        $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
        $principal = New-Object Security.Principal.WindowsPrincipal($identity)
        $script:canRun = $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    }
    $script:key = 'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIEintegrationkeymaterial= integration'
}

Describe 'Gateway integration' -Tag 'Integration' {
    BeforeEach {
        if (-not $script:canRun) { Set-ItResult -Skipped -Because 'requires HOPRELAY_INTEGRATION=1 and elevation' }
    }

    It 'installs, becomes idempotent, and uninstalls cleanly' {
        if (-not $script:canRun) { return }
        $statePath = Join-Path $env:ProgramData 'HopRelay\state.json'
        $keyPath = Join-Path $env:ProgramData 'ssh\administrators_authorized_keys'
        $serviceBefore = Get-Service -Name sshd
        $builtInBefore = Get-NetFirewallRule -Name 'OpenSSH-Server-In-TCP' -ErrorAction SilentlyContinue
        $keyExistedBefore = Test-Path -LiteralPath $keyPath -PathType Leaf
        $keySddlBefore = $null
        if ($keyExistedBefore) { $keySddlBefore = (Get-Acl -LiteralPath $keyPath).Sddl }
        $standbyBefore = @(powercfg /query SCHEME_CURRENT SUB_SLEEP STANDBYIDLE)
        $lidBefore = @(powercfg /query SCHEME_CURRENT SUB_BUTTONS LIDACTION)

        try {
            $first = @(Install-HopRelayGateway -AllowedClientAddress 127.0.0.1 -PublicKey $script:key -KeepAwake)
            $first.Status | Should -Not -Contain 'WouldApply'

            $rule = Get-NetFirewallRule -Name 'HopRelay-SSH-In' -ErrorAction Stop
            [string]$rule.Enabled | Should -Be 'True'
            ($rule | Get-NetFirewallPortFilter).LocalPort | Should -Be 22
            ($rule | Get-NetFirewallAddressFilter).RemoteAddress | Should -Be '127.0.0.1'
            (Get-Service -Name sshd).Status | Should -Be 'Running'

            [IO.File]::ReadAllText($keyPath) | Should -Match 'AAAAC3NzaC1lZDI1NTE5AAAAIEintegrationkeymaterial='
            $acl = Get-Acl -LiteralPath $keyPath
            $acl.AreAccessRulesProtected | Should -BeTrue
            $acl.Access.Count | Should -Be 2

            $second = @(Install-HopRelayGateway -AllowedClientAddress 127.0.0.1 -PublicKey $script:key -KeepAwake)
            $second.Status | Should -Be @('AlreadyCompliant','AlreadyCompliant','AlreadyCompliant','AlreadyCompliant')
        }
        finally {
            if (Test-Path -LiteralPath $statePath) {
                Uninstall-HopRelayGateway | Out-Null
            }
        }

        Test-Path -LiteralPath $statePath | Should -BeFalse
        Get-NetFirewallRule -Name 'HopRelay-SSH-In' -ErrorAction SilentlyContinue | Should -BeNullOrEmpty
        if (Test-Path -LiteralPath $keyPath) {
            [IO.File]::ReadAllText($keyPath) | Should -Not -Match 'AAAAC3NzaC1lZDI1NTE5AAAAIEintegrationkeymaterial='
        }
        $serviceAfter = Get-Service -Name sshd
        [string]$serviceAfter.Status | Should -Be ([string]$serviceBefore.Status)
        [string]$serviceAfter.StartType | Should -Be ([string]$serviceBefore.StartType)
        $builtInAfter = Get-NetFirewallRule -Name 'OpenSSH-Server-In-TCP' -ErrorAction SilentlyContinue
        if ($null -eq $builtInBefore) {
            $builtInAfter | Should -BeNullOrEmpty
        } else {
            [string]$builtInAfter.Enabled | Should -Be ([string]$builtInBefore.Enabled)
        }
        if ($keyExistedBefore) {
            (Get-Acl -LiteralPath $keyPath).Sddl | Should -Be $keySddlBefore
        }
        @(powercfg /query SCHEME_CURRENT SUB_SLEEP STANDBYIDLE) | Should -Be $standbyBefore
        @(powercfg /query SCHEME_CURRENT SUB_BUTTONS LIDACTION) | Should -Be $lidBefore
    }
}
