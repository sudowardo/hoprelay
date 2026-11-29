# HopRelay

HopRelay automates using an authorized Windows machine as an SSH jump host ("gateway") for a client PC. A typical gateway is a laptop that is already connected to a corporate VPN.

HopRelay is an orchestration toolkit, not a VPN and not an SSH implementation. It configures and diagnoses existing platform tools: OpenSSH `ssh`/`sshd`, Windows Firewall, Windows power settings, ACLs, and PowerShell commands over plain ssh.

## Roles and placeholders

| Role | Meaning | Placeholder used in examples |
|---|---|---|
| client | Your main PC, where you run ssh and use the generated configuration. | `192.0.2.20` |
| gateway | The Windows machine connected to the VPN, used as the jump host. | `192.0.2.11` |
| target | A server reachable only through the gateway. | `bastion.example.com` |

All addresses and hostnames in this README are documentation placeholders. Replace them with your own values. Run `ipconfig` on each machine and use the IPv4 address by which the other machine can reach it; on the gateway, run `whoami` to get the gateway user in the exact `DOMAIN\user` or `computer\user` form. HopRelay is CLI-only: setup and daily use are PowerShell and OpenSSH commands, with no GUI.

## Requirements

Gateway:

- Windows PowerShell 5.1 or PowerShell 7.
- An elevated PowerShell session for install and uninstall.
- Windows OpenSSH Server already installed, with the `sshd` service present. HopRelay deliberately does not install it. In an elevated PowerShell session, install the capability with:

  ```powershell
  Add-WindowsCapability -Online -Name OpenSSH.Server~~~~0.0.1.0
  ```

  When that capability is unavailable on the machine, install OpenSSH instead with:

  ```powershell
  winget install Microsoft.OpenSSH.Preview --source winget
  ```

- The gateway account used by the client must be a local administrator because Windows OpenSSH uses `administrators_authorized_keys` for administrator accounts.

Client:

- Windows PowerShell 5.1 or PowerShell 7.
- OpenSSH `ssh` and `ssh-keygen` available on `PATH`.
- A private key configured in the HopRelay config file. `Initialize-HopRelayConfig` can create the key pair and configuration during setup.

## Setup, step by step

1. **(client) Create the client configuration.** From a repository checkout, import the module and run the wizard:

   ```powershell
   Import-Module ./src/HopRelay/HopRelay.psd1
   Initialize-HopRelayConfig
   ```

   The wizard asks for the gateway address and gateway user, the private-key path, an optional browser SOCKS port, an optional VPN adapter pattern, and any targets. If the private key is missing, it offers to create the key pair. It then writes `$env:APPDATA\HopRelay\config.json` and the generated ssh include files.

   A key pair is two matching files: the private key stays on the client and must not be copied anywhere, while the `.pub` public key is the only key file you copy to the gateway. The manual equivalent of the wizard's key generation is:

   ```powershell
   ssh-keygen -t ed25519 -f $HOME\.ssh\hoprelay_ed25519
   ```

   This produces `hoprelay_ed25519` (private) and `hoprelay_ed25519.pub` (public).

2. **(client) Include the generated ssh configuration.** Add this line manually at the **top** of `~/.ssh/config`; create that file if it does not exist:

   ```sshconfig
   Include hoprelay.d/*.conf
   ```

   Placement matters: an `Include` placed after a `Host` block is scoped to that block, so it will not behave as a global include.

3. **(client -> gateway) Transfer the public key and the repository.** Copy only the `.pub` file to the gateway, for example with a USB drive or a shared folder. You can also paste its single line directly in the next step with `-PublicKey '<line>'` instead of `-PublicKeyPath`. Do not copy the private key. Copy or clone this repository onto the gateway as well.

4. **(gateway) Install the gateway side.** Sitting at the gateway machine, open an elevated PowerShell session, import the module, and run:

   ```powershell
   Import-Module ./src/HopRelay/HopRelay.psd1
   Install-HopRelayGateway `
       -AllowedClientAddress 192.0.2.20 `
       -PublicKeyPath C:\path\to\hoprelay_ed25519.pub `
       -KeepAwake
   ```

   `-AllowedClientAddress` is the IPv4 address of the client PC as seen from the gateway. Use `-WhatIf` to preview the changes. Each step reports `Applied` or `AlreadyCompliant`, so it is safe on a machine that was partly configured by hand.

   This creates the `HopRelay-SSH-In` firewall rule scoped to the client source address, disables the broad built-in OpenSSH firewall rule when necessary, appends the public key to `administrators_authorized_keys`, locks down that file's ACL, and optionally prevents AC sleep/lid sleep.

   To revert:

   ```powershell
   Uninstall-HopRelayGateway
   ```

5. **(client) Diagnose the path.**

   ```powershell
   Test-HopRelay
   ```

6. **(client) Use the tunnel.** Use the target aliases generated in `~/.ssh/hoprelay.d`:

   ```powershell
   ssh bastion
   sftp bastion
   scp bastion:/path/file .
   ```

   For browser access through the gateway, open the SOCKS tunnel in one PowerShell window:

   ```powershell
   ssh -N <gateway>-socks
   ```

   While that command stays open, start a browser with a separate profile and explicit SOCKS proxy. Chrome example:

   ```powershell
   & "C:\Program Files\Google\Chrome\Application\chrome.exe" `
       --proxy-server="socks5://127.0.0.1:1080" `
       --user-data-dir="$env:TEMP\hoprelay-chrome"
   ```

   The tunnel must stay open while browsing. Closing the `ssh -N` window closes the proxy connection.

## Client config reference

`config.json` is the single file on the client that describes your gateway(s) and targets. `Initialize-HopRelayConfig` writes it by default, and you can also copy `config/hoprelay.example.json` and edit it by hand; every command accepts `-ConfigPath` to use a file elsewhere.

Default path: `$env:APPDATA\HopRelay\config.json`.

```json
{
  "schemaVersion": 1,
  "gateways": [
    {
      "name": "lab-gw",
      "host": "192.0.2.11",
      "port": 22,
      "user": "EXAMPLE\\alice",
      "identityFile": "~/.ssh/hoprelay_lab",
      "socksPort": 1080,
      "vpnAdapterPattern": "Fortinet*",
      "targets": [
        {
          "name": "bastion",
          "host": "bastion.example.com",
          "port": 22,
          "user": "ubuntu",
          "identityFile": "~/.ssh/bastion_key"
        }
      ]
    }
  ]
}
```

- `schemaVersion`: must be `1`.
- `name`: lowercase letters, digits, and hyphens; must start with a letter or digit. Names become SSH `Host` aliases and must be unique across gateways, generated `-socks` aliases, and targets.
- `host`: gateway or target host. Required.
- `port`: optional, default `22`.
- `user`: gateway user is required. Target user is optional. Backslashes are doubled in JSON: `EXAMPLE\\alice` in the file means the user `EXAMPLE\alice`.
- `identityFile`: gateway identity file is required. Target identity file is optional. Paths may start with `~`.
- `socksPort`: optional. When present, a separate `<gateway>-socks` host is generated with `DynamicForward 127.0.0.1:<port>`.
- `vpnAdapterPattern`: optional `Get-NetAdapter` `InterfaceDescription` wildcard pattern checked on the gateway.
- Unknown properties are validation errors so misspellings are not silently ignored.

## Test-HopRelay checks

| Check | Scope | Meaning | Common failure cause |
|---|---|---|---|
| `IdentityFile` | client | The configured private key path exists. | Key file missing or wrong path. |
| `GatewayTcp` | client | TCP connect to gateway host and port. | Gateway asleep/off, changed IP, or firewall source restriction. |
| `GatewayAuth` | client through gateway | Batch-mode SSH authentication and `hostname` execution. | Key not authorized, ACL wrong, or host key unverified. |
| `VpnAdapter` | gateway | Count of matching VPN adapters whose status is `Up`. | VPN disconnected on gateway. Emitted only when `vpnAdapterPattern` is configured. |
| `TargetDns` | gateway | Target hostname resolves from the gateway. | Wrong name, missing FQDN suffix, or VPN DNS problem. IP literals pass without DNS. |
| `TargetTcp` | gateway | TCP connect from the gateway to target host and port. | Target down or port filtered by VPN policy. |

The first failing gateway-level check skips later gateway checks and target checks because their results would not be meaningful.

## Rollback

`Install-HopRelayGateway` records only rollback metadata in `$env:ProgramData\HopRelay\state.json` after each applied step. `Uninstall-HopRelayGateway` reverts recorded steps in reverse order. It restores the sshd startup/running state, removes the HopRelay firewall rule, restores the built-in firewall rule only when HopRelay disabled it, removes only the installed public-key line, restores the prior authorized-keys ACL, and restores prior power values.

No automatic rollback is attempted after a mid-install failure; the error identifies the failed step and instructs you to run uninstall so the rollback decision remains explicit.

## Security notes

- The client config lives outside the repository by default.
- HopRelay stores key paths, never private-key material.
- Prefer a passphrase-protected key plus ssh-agent over an unprotected key.
- The generated firewall rule is scoped to one configured client source address. The broad built-in `OpenSSH-Server-In-TCP` rule is disabled when it is enabled.
- The generated `-socks` SSH host is separate because a host using `DynamicForward` and `ExitOnForwardFailure` cannot be opened twice concurrently.

## Authorized use

Use HopRelay only on machines and networks you are authorized to operate. Before using a corporate device as a relay, check your organization's security and acceptable-use policies. Authorization and policy compliance are your responsibility.

## Assumptions and limitations

- The gateway account is a local administrator, so `administrators_authorized_keys` applies.
- OpenSSH Server must be installed before use; HopRelay deliberately does not install operating-system capabilities.
- `vpnAdapterPattern` depends on the VPN client and adapter description on the gateway.
- ExecutionPolicy may be restricted by GPO. Importing the module can require an appropriate policy or a signed build in managed environments.
- Power-setting availability depends on the machine. If a powercfg setting is not exposed by the machine or current power scheme, the Power step treats that setting as not applicable, skips changing it, and warns; partial or garbled output still fails explicitly rather than assuming a default.

## Roadmap

- `0.1.0`: this MVP, including the interactive `Initialize-HopRelayConfig` setup wizard.
- `0.2.0`: config backup/restore and multi-gateway validation in real use.
- `0.3.0`: extended diagnostics such as latency, `-AsJson`, and gateway IP-change detection.
- Later versions only when a concrete need exists.

## License

MIT. See [LICENSE](LICENSE).
