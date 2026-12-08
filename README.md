# HopRelay

HopRelay automates using an authorized Windows machine as an SSH jump host ("gateway") for a client PC. A typical gateway is a laptop that is already connected to a corporate VPN.

HopRelay is an orchestration toolkit, not a VPN and not an SSH implementation. It configures and diagnoses existing platform tools: OpenSSH `ssh`/`sshd`, Windows Firewall, Windows power settings, ACLs, and PowerShell commands over plain ssh.

## Roles and placeholders

| Role | Meaning | Placeholder used in examples |
|---|---|---|
| client | Your main PC, where you run ssh and use the generated configuration. | `192.0.2.20` |
| gateway | The Windows machine connected to the VPN, used as the jump host. | `192.0.2.11` |
| target | A server reachable only through the gateway. | `bastion.example.com` |

All addresses and hostnames in this README are documentation placeholders. Replace them with your own values. Run `ipconfig` on each machine and use the IPv4 address by which the other machine can reach it; on the gateway, run `whoami` to get the gateway user in the exact `DOMAIN\user` or `computer\user` form. HopRelay can be driven entirely with PowerShell and OpenSSH commands; a Windows desktop app is also included for the client-side setup flow.

## Desktop app

The desktop app is a Windows-only client for the same PowerShell engine. Build it from a repository checkout with:

```powershell
cd gui
cargo build --release
```

This produces a single `gui/target/release/hoprelay.exe`. The PC still needs Windows PowerShell and the OpenSSH client tools (`ssh`, `ssh-keygen`, and `ssh-keyscan`) on `PATH`.

![Relay tab](docs/images/relay.png)

_The Relay tab: the link chain from this PC to the laptop and its services._

![Laptop tab](docs/images/laptop.png)

_The Laptop tab: health readings collected from the laptop._

![Setup tab](docs/images/setup.png)

_The Setup tab: the guided first-run sequence._

The app has three tabs, switched with the mouse or the keys `1`, `2`, and `3`:

- **Relay** is the main screen. It shows the chain from this PC to the laptop, the VPN, and each configured service, and it is where services are switched on and off.
- **Laptop** shows health readings collected from the laptop: temperature, processor, memory, disk, power, Windows, network, and the SSH service.
- **Setup** is the guided first-run sequence: key for this PC, laptop connection, laptop bundle, services, and resetting this PC. The app opens here when no configuration exists.

The normal flow is:

1. Fill in the steps on the **Setup** tab and save the client configuration.
2. Create the zip on the **Laptop bundle** step of the Setup tab.
3. Copy the zip to the laptop, extract it, and run `Setup-Gateway.cmd` there.
4. Use the **Relay** tab day to day.

### Services and local ports

A target with a `localPort` can be switched on from the Relay tab (click its switch, or select the row and press `space`). Switching it on publishes the target at `127.0.0.1:<localPort>` on this PC for any client program. For example, with the target `bastion.example.com:22` configured with local port `2222`, pointing any ssh client at `127.0.0.1:2222` reaches the bastion; the name `bastion.example.com` is resolved from the laptop, so it does not need to resolve on this PC. The switch reflects the real state of the tunnel: if ssh fails or the tunnel dies, the switch turns itself off and the row shows the ssh error.

The **Browser** row appears when `socksPort` is configured. Switching it on opens a SOCKS5 proxy at `127.0.0.1:<socksPort>`, and pressing `b` launches Chrome or Edge in a separate profile that uses it. This is the recommended way to reach web applications through the relay, because the browser still uses the real URL: bookmarks, redirects, and certificates keep working. For other clients, using the real host name instead of `127.0.0.1` is configured in the client program itself (for ssh, in `~/.ssh/config` with the laptop as jump host); HopRelay never edits the hosts file.

### Laptop readings and shutdown

The app checks the link every minute with a light query and reads the full laptop details only while the Laptop tab is open; while the app is hidden in the notification area it does not query the laptop at all.

The Laptop tab readings are best-effort: depending on the machine, several of them (temperature, Wi-Fi signal, battery health, and the lid action in particular) may show `n/a`. The **Shut down** button at the top right asks for confirmation in place before doing anything and has no keyboard shortcut. The laptop is expected to be turned off when not in use; after turning it on, the VPN has to be connected by hand before the relay comes up.

### Trust and reset

The first SSH connection uses trust-on-first-use: the app scans the laptop host key and shows its SHA256 fingerprint, which must match the fingerprint printed by `Setup-Gateway.cmd` on the laptop before you click **Trust this laptop**.

The **Reset this PC** step on the Setup tab removes HopRelay's generated ssh include files and its client configuration, and optionally the generated key pair. It shows the list of what would be removed before asking for confirmation. It does not change the laptop, and it leaves `~/.ssh/config` and `known_hosts` untouched.

Keyboard hints are shown in the footer of each tab and every one of them can also be clicked: `up`/`down` move the selection, `space` switches a service, `enter` copies its `127.0.0.1` address, `b` opens the browser through the laptop, and `r` refreshes the status.

Closing the window hides HopRelay to the notification area so the tunnels keep running; clicking the tray icon brings the window back, and quitting is done from the tray icon's menu.

Desktop app limitations:

- It edits one gateway at a time and has no add/delete-gateway interface.
- Keys generated by the app have no passphrase.
- Tunnels only live while the app is running. Closing the window keeps HopRelay running in the notification area with its tunnels; quitting from the tray icon's menu stops them.
- The status readings and tunnels are covered by unit tests and have been exercised against a single real laptop only.
- The app never edits `~/.ssh/config` and does not install OpenSSH Server.
- The bundle scripts are unsigned and may be blocked by execution policy on managed laptops.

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
          "identityFile": "~/.ssh/bastion_key",
          "localPort": 2222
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
- `localPort`: optional, per target, an integer from 1024 through 65535. When present, the desktop app can publish the target at `127.0.0.1:<localPort>` on this PC. All `localPort` values and `socksPort` share one namespace across the whole config and must be unique, because they all bind loopback ports on the client.
- `socksPort`: optional. When present, a separate `<gateway>-socks` host is generated with `DynamicForward 127.0.0.1:<port>`.
- `vpnAdapterPattern`: optional network adapter description wildcard pattern checked on the gateway (matches the `InterfaceDescription` values shown by `Get-NetAdapter`, queried via `.NET` `NetworkInterface` for low overhead).
- Unknown properties are validation errors so misspellings are not silently ignored.

## Additional engine commands

The desktop app uses these commands through `Invoke-HopRelayBridgeRequest`, its internal single-line JSON entry point; they are also usable from PowerShell:

- `Get-HopRelayGatewayStatus`: collects reachability, battery, uptime, VPN adapter, and best-effort temperature status from a gateway without entering the full diagnostic path. `-Quick` skips the slower readings (processor, memory, disk, network, uptime, sshd, and firewall) and leaves them empty. The ssh call is cut off after 30 seconds and reported as an error.
- `New-HopRelayGatewayBundle`: creates a self-contained zip used to configure a gateway machine, embedding the module, the client public key, and setup/undo launchers.
- `Invoke-HopRelayBundle`: executes a bundle on the gateway and is normally started through `Setup-Gateway.cmd` or `Undo-Gateway.cmd`.
- `Reset-HopRelayClient`: removes generated client-side HopRelay files, optionally including the key pair, while leaving `~/.ssh/config` and `known_hosts` alone.
- `Stop-HopRelayGateway`: shuts down the gateway machine over ssh; used by the desktop app's **Shut down** button.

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
- `0.2.0`: the Windows desktop app, with the Relay/Laptop/Setup tabs and local-port tunnels.
- `0.3.0`: config backup/restore and multi-gateway validation in real use.
- `0.4.0`: extended diagnostics such as latency, `-AsJson`, and gateway IP-change detection.
- Later versions only when a concrete need exists.

## License

MIT. See [LICENSE](LICENSE).
