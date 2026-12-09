# HopRelay agent instructions

## Bootstrap and checks

Use PowerShell 7 for bootstrap when available:

```powershell
pwsh -NoProfile -File tools/Install-DevTools.ps1
```

Run PowerShell checks under both engines:

```powershell
powershell.exe -NoProfile -File tools/Invoke-Checks.ps1
pwsh -NoProfile -File tools/Invoke-Checks.ps1
```

Tools are pinned in `.tools/` by `tools/Install-DevTools.ps1`. Do not install modules globally.

## GUI (Slint 1.19 + Rust)

The desktop app lives in `gui/` (`gui/ui/*.slint` for layout/theme, `gui/src/*.rs` for state, tunnels, askpass, single-instance, and the PowerShell JSON bridge). `gui/build.rs` watches `../src/HopRelay` so `include_dir!` embeds the latest PowerShell module.

Run Rust checks from `gui/`:

```powershell
cargo fmt --check
cargo clippy --all-targets -- -D warnings
cargo test
cargo build --release
```

During development, the desktop app must only ever be run with `HOPRELAY_HOME` pointing at a temporary directory (and `HOPRELAY_HOSTS_PATH` pointing at a temporary file if testing hosts sync/clear). Never run it against the real user configuration or the real Windows `hosts` file.

To inspect the UI without a laptop, use demo mode (built-in sample data; never spawns PowerShell, ssh, or a browser, and skips the single-instance mutex so captures can run alongside a live instance):

```powershell
$tmp = (New-Item -ItemType Directory -Path (Join-Path $env:TEMP ([guid]::NewGuid()))).FullName
$env:HOPRELAY_HOME = $tmp
$env:HOPRELAY_DEMO = 'good'             # good | restart | off | vpn | battery | service-down | untrusted
$env:HOPRELAY_DEMO_TAB = 'relay'        # relay | laptop | setup
$env:HOPRELAY_SCREENSHOT = "$tmp\hoprelay-shot.png"
Start-Process -FilePath ./target/release/hoprelay.exe -Wait
```

Additional demo knobs:
- `HOPRELAY_DEMO_SETUP_OPEN=1|services|domains` opens the Bundle, Services, or Local domains step on the Setup tab.
- `HOPRELAY_DEMO_OTP=1` opens the inline Authenticator code prompt on the `records-db` service in Relay.
- `HOPRELAY_DEMO_CONFIRM=1` shows the in-place shutdown confirmation on the Laptop tab.
- `HOPRELAY_DEMO_HOSTKEY=1` pre-fills a fake fingerprint when `HOPRELAY_DEMO=untrusted`.
- `HOPRELAY_DEMO_TRAY=1` enables the notification-area tray icon (off by default in demo mode so demo processes cannot linger hidden).

Visual changes to the app follow [DESIGN.md](DESIGN.md); read it before changing layout, spacing, color, or type.

## Safety constraints

- Never execute real system-changing paths on a development machine: no real firewall, service, ACL, `powercfg`, or Windows `hosts` changes.
- Never write to `C:\ProgramData`, `C:\Windows\System32\drivers\etc\hosts`, user `.ssh` directories, or `%APPDATA%\HopRelay` during development or tests.
- Always pass `-HostsPath` on `TestDrive:` in PowerShell tests and `HOPRELAY_HOSTS_PATH` in GUI dev/tests.
- Do not read `~/.ssh/config` and do not SSH anywhere.
- Unit tests must mock every system-touching call and use `TestDrive:` for files.
- Do not run Integration tests locally. They are for CI or disposable VMs only.
- Do not use real IP addresses or hostnames. Use RFC 5737 ranges, `127.0.0.0/8` loopback addresses, and `example.com`.
