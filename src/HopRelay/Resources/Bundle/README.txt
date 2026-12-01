This bundle configures this Windows machine as a HopRelay SSH gateway.
OpenSSH Server must already be installed before running setup.
Install it in an elevated PowerShell session with: Add-WindowsCapability -Online -Name OpenSSH.Server~~~~0.0.1.0
If that capability is unavailable, use: winget install Microsoft.OpenSSH.Preview --source winget
Copy or extract the whole bundle folder to this machine and keep all files together.
Double-click Setup-Gateway.cmd and accept the elevation prompt.
When setup finishes, compare the printed host key fingerprint with the fingerprint shown by the HopRelay app before trusting it.
Undo-Gateway.cmd reverts the HopRelay gateway changes.
If script execution is blocked by policy, run the manual commands from the main HopRelay README instead.
The bundle never needs your private key; it contains only the client public key line.
