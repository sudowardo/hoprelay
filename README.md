# HopRelay

Use a Windows laptop already connected to a corporate VPN as a quiet, reliable SSH relay for your main PC.

```text
Your PC ──(LAN)──► VPN Laptop ──(VPN)──► Internal Web / SSH / Bastion ──► Private DBs & Servers
```

HopRelay is an orchestration toolkit — not a VPN or custom SSH stack. It configures and drives native Windows tools (`ssh`/`sshd`, Windows Firewall, ACLs, power settings, and an optional managed block in Windows `hosts`) from a single PowerShell engine and a lightweight Rust/Slint desktop app.

---

## Quick start (Desktop app)

**Requirements:** Windows 10/11 with OpenSSH client (`ssh`, `ssh-keygen`, `ssh-keyscan`) on `PATH` on your PC, and OpenSSH Server (`sshd`) installed on the laptop.

```powershell
cd gui
cargo build --release
```

Run `gui\target\release\hoprelay.exe` and follow the **Setup** tab:

1. **Key & Laptop** — generate an ed25519 key on your PC and enter the laptop's IPv4, Windows account (`whoami`), and optional VPN adapter pattern (e.g. `Fortinet*`).
2. **Laptop bundle** — create the zip, copy it to the laptop, extract it, and run `Setup-Gateway.cmd` (as Admin).
3. **Services & Local domains** — add your internal services and optionally click **Sync hosts (Admin)** to access them by their real domain name.
4. **Relay** — toggle services on/off day to day, or press `b` to open an isolated browser routed through the laptop.

---

## Screenshots

| Relay | Laptop | Setup |
|---|---|---|
| ![Relay tab](docs/images/relay.png) | ![Laptop tab](docs/images/laptop.png) | ![Setup tab](docs/images/setup.png) |

---

## What it does

- **Direct tunnels & real domains (`127.0.10.x` + managed `hosts`)**
  - Each service can opt into **Use real domain (Windows hosts)**. HopRelay assigns a dedicated loopback IP (`127.0.10.1`, `127.0.10.2`, ...) so multiple services can share native ports (`22`, `443`, `5432`) without colliding.
  - Point MobaXterm, DBeaver, browsers, or local test scripts directly at real hostnames (`https://alfresco-dev.example.com`, `bastion.example.com:22`, `db.example.com:5432`) with TLS/SNI intact.
  - Only touches lines between `# BEGIN HopRelay managed hosts` and `# END HopRelay managed hosts` in `C:\Windows\System32\drivers\etc\hosts` — 100% reversible via **Clear hosts (Admin)** or `Clear-HopRelayHostsFile`.
- **2-hop services via bastion + MFA**
  - Supports private servers and databases reachable only through a bastion (even when the second-hop key lives exclusively on the bastion).
  - **Headless mode (default):** asks for your 6-digit authenticator code inline inside HopRelay and runs the 2-hop tunnel silently in the background (no black console window; OTP is delivered once over a random-token loopback socket and never written to disk or CLI args).
  - **Interactive shell mode:** optionally opens a console window that lands you directly inside the destination server while keeping the DB tunnel up under a single MFA prompt.
- **Browser proxy (`b`)**
  - Opens Chrome or Edge in an isolated profile over SOCKS5 with `--host-resolver-rules` so internal VPN hostnames resolve on the laptop instead of leaking or failing locally.
- **Lightweight on the laptop**
  - Quick status polls every 60s skip WMI/CIM (`Get-NetAdapter`, CPU/memory/temperature) and only run full telemetry while the **Laptop** tab is open.
  - Closing the window hides HopRelay to the system tray (single-instance; re-opening the `.exe` brings the window back) and pauses polling and animations while hidden.

**Keyboard shortcuts:** `1`/`2`/`3` switch tabs · `↑`/`↓` select · `space` toggle service · `enter` copy address · `b` open browser · `r` refresh.

---

## Client configuration (`%APPDATA%\HopRelay\config.json`)

All addresses below are RFC 5737 / loopback documentation placeholders:

```json
{
  "schemaVersion": 1,
  "gateways": [
    {
      "name": "hp-laptop",
      "host": "192.0.2.11",
      "port": 22,
      "user": "EXAMPLE\\alice",
      "identityFile": "~/.ssh/hoprelay_ed25519",
      "socksPort": 1080,
      "vpnAdapterPattern": "Fortinet*",
      "targets": [
        {
          "name": "alfresco-dev",
          "host": "alfresco-dev.example.com",
          "port": 443,
          "localPort": 443,
          "bindAddress": "127.0.10.1",
          "mapHost": true
        },
        {
          "name": "records-db",
          "host": "192.0.2.50",
          "port": 5432,
          "user": "migrator",
          "localPort": 5432,
          "bindAddress": "127.0.10.2",
          "mapHost": true,
          "localHostname": "db.example.com",
          "viaBastion": {
            "host": "bastion.example.com",
            "port": 22,
            "user": "ops",
            "identityFile": "~/.ssh/bastion_rsa",
            "forwardPort": 5433,
            "remoteBindHost": "127.0.0.1",
            "openShell": false
          }
        }
      ]
    }
  ]
}
```

---

## PowerShell CLI (optional)

Everything the desktop app does is backed by `src/HopRelay/HopRelay.psd1` and can be driven from PowerShell 5.1 or PowerShell 7:

<details>
<summary>Show PowerShell commands</summary>

```powershell
Import-Module ./src/HopRelay/HopRelay.psd1

# Client setup & diagnostics
Initialize-HopRelayConfig                 # interactive wizard -> config.json + ~/.ssh/hoprelay.d/*.conf
Test-HopRelay                             # batched end-to-end diagnostics (key, TCP, SSH, VPN, targets)
Export-HopRelaySshConfig                  # regenerate ~/.ssh/hoprelay.d/*.conf (add `Include hoprelay.d/*.conf` at top of ~/.ssh/config)
Get-HopRelayGatewayStatus [-Quick]        # laptop health & service reachability
Stop-HopRelayGateway                      # shut down the laptop over SSH
Reset-HopRelayClient [-RemoveKeys]        # remove client config & generated SSH includes

# Managed Windows hosts block (Admin for Sync/Clear)
Get-HopRelayHostsStatus
Sync-HopRelayHostsFile
Clear-HopRelayHostsFile

# Gateway (run elevated on the laptop, or use the zip from New-HopRelayGatewayBundle)
Install-HopRelayGateway -AllowedClientAddress 192.0.2.20 -PublicKeyPath C:\path\to\hoprelay_ed25519.pub -KeepAwake
Uninstall-HopRelayGateway                 # reverts sshd, firewall, authorized_keys ACL, and powercfg from state.json
```

**Installing OpenSSH Server on the laptop** (HopRelay does not install OS capabilities):

```powershell
Add-WindowsCapability -Online -Name OpenSSH.Server~~~~0.0.1.0
# Or if unavailable: winget install Microsoft.OpenSSH.Preview --source winget
```

</details>

---

## Security & rollback

- **Scoped gateway firewall:** creates `HopRelay-SSH-In` restricted to your PC's IPv4 and disables the broad built-in `OpenSSH-Server-In-TCP` rule when enabled.
- **Reversible gateway install:** `Install-HopRelayGateway` records prior state atomically in `%ProgramData%\HopRelay\state.json`; `Uninstall-HopRelayGateway` restores sshd, firewall, only the keys HopRelay added (plus prior ACL), and power settings in reverse order.
- **No secrets stored:** `config.json` stores key paths only, never private keys or OTP codes.
- **Authorized use:** use HopRelay only on devices and networks you are authorized to operate.

---

## License

MIT. See [LICENSE](LICENSE).
