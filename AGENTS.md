# HopRelay agent instructions

## Bootstrap and checks

Use PowerShell 7 for bootstrap when available:

```powershell
pwsh -NoProfile -File tools/Install-DevTools.ps1
```

Run checks under both engines:

```powershell
powershell.exe -NoProfile -File tools/Invoke-Checks.ps1
pwsh -NoProfile -File tools/Invoke-Checks.ps1
```

Tools are pinned in `.tools/` by `tools/Install-DevTools.ps1`. Do not install modules globally.

## GUI

Run Rust checks from `gui/`:

```powershell
cargo fmt --check
cargo clippy --all-targets -- -D warnings
cargo test
cargo build --release
```

During development, the desktop app must only ever be run with `HOPRELAY_HOME` pointing at a temporary directory. Never run it against the real user configuration.

To look at the UI without a laptop, use demo mode, which uses built-in sample data and never spawns PowerShell, ssh, or a browser:

```powershell
$env:HOPRELAY_HOME = (New-Item -ItemType Directory -Path (Join-Path $env:TEMP ([guid]::NewGuid()))).FullName
$env:HOPRELAY_DEMO = 'restart'          # good | restart | off | vpn | battery
$env:HOPRELAY_DEMO_TAB = 'relay'        # relay | laptop | setup
$env:HOPRELAY_SCREENSHOT = "$env:TEMP\hoprelay-shot.png"   # writes a PNG after ~1.5 s and exits
./target/release/hoprelay.exe
```

Additional demo knobs: `HOPRELAY_DEMO_SETUP_OPEN=1` opens the bundle step on the Setup tab, `HOPRELAY_DEMO_CONFIRM=1` shows the shutdown confirmation on the Laptop tab, `HOPRELAY_DEMO=untrusted` shows the confirm-laptop row, `HOPRELAY_DEMO_HOSTKEY=1` pre-fills a fake fingerprint in it, and `HOPRELAY_DEMO_TRAY=1` enables the notification-area tray icon (off by default in demo mode so demo processes cannot linger hidden).

Visual changes to the app follow the design language in `.devin/skills/hoprelay-design`; read it before changing layout, spacing, color, or type.

## Safety constraints

- Never execute real system-changing paths on a development machine: no real firewall, service, ACL, or powercfg changes.
- Never write to `C:\ProgramData`, user `.ssh` directories, or `%APPDATA%\HopRelay` during development or tests.
- Do not read `~/.ssh/config` and do not SSH anywhere.
- Unit tests must mock every system-touching call and use `TestDrive:` for files.
- Do not run Integration tests locally. They are for CI or disposable VMs only.
- Do not use real IP addresses or hostnames. Use RFC 5737 ranges, `127.0.0.1`, and `example.com`.
