# HopRelay

HopRelay automates using an authorized Windows machine as an SSH jump host ("gateway") for a client PC. A typical gateway is a laptop that is already connected to a corporate VPN.

HopRelay is an orchestration toolkit, not a VPN and not an SSH implementation. It configures and diagnoses existing platform tools: OpenSSH `ssh`/`sshd`, Windows Firewall, Windows power settings, ACLs, and PowerShell commands over plain ssh.

## Requirements

Gateway:

- Windows PowerShell 5.1 or PowerShell 7.
- An elevated PowerShell session for install and uninstall.
- Windows OpenSSH Server already installed, with the `sshd` service present.
- The gateway account used by the client must be a local administrator because Windows OpenSSH uses `administrators_authorized_keys` for administrator accounts.

Client:

- Windows PowerShell 5.1 or PowerShell 7.
- OpenSSH `ssh` available on `PATH`.
- A private key configured in the HopRelay config file.

## Quick start

From a repository checkout, import the module first:

```powershell
Import-Module ./src/HopRelay/HopRelay.psd1
```

### On the gateway

From an elevated PowerShell session:

```powershell
Install-HopRelayGateway `
    -AllowedClientAddress 192.0.2.20 `
    -PublicKeyPath C:\path\to\client_ed25519.pub `
    -KeepAwake
```

This creates the `HopRelay-SSH-In` firewall rule scoped to the client source address, disables the broad built-in OpenSSH firewall rule when necessary, appends the public key to `administrators_authorized_keys`, locks down that file's ACL, and optionally prevents AC sleep/lid sleep.

To revert:

```powershell
Uninstall-HopRelayGateway
```

### On the client

Copy `config/hoprelay.example.json` to `$env:APPDATA\HopRelay\config.json` and edit it. Then generate include files:

```powershell
Export-HopRelaySshConfig
```

Add this line manually at the **top** of `~/.ssh/config`:

```sshconfig
Include hoprelay.d/*.conf
```

Placement matters: an `Include` placed after a `Host` block is scoped to that block, so it will not behave as a global include.

Then diagnose the path:

```powershell
Test-HopRelay
ssh bastion
```

## Client config reference

Default path: `$env:APPDATA\HopRelay\config.json`. Every command accepts `-ConfigPath`.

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
- `user`: gateway user is required. Target user is optional.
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

- `0.1.0`: this MVP.
- `0.2.0`: config backup/restore and multi-gateway validation in real use.
- `0.3.0`: extended diagnostics such as latency, `-AsJson`, and gateway IP-change detection.
- Later versions only when a concrete need exists.

## License

MIT. See [LICENSE](LICENSE).
