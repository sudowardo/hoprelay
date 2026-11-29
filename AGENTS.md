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

## Safety constraints

- Never execute real system-changing paths on a development machine: no real firewall, service, ACL, or powercfg changes.
- Never write to `C:\ProgramData`, user `.ssh` directories, or `%APPDATA%\HopRelay` during development or tests.
- Do not read `~/.ssh/config` and do not SSH anywhere.
- Unit tests must mock every system-touching call and use `TestDrive:` for files.
- Do not run Integration tests locally. They are for CI or disposable VMs only.
- Do not use real IP addresses or hostnames. Use RFC 5737 ranges, `127.0.0.1`, and `example.com`.
