# MAC Tray

A Windows tray utility that changes the MAC address of one chosen network adapter, with an automatic rollback if you do not confirm the connection.

## Status
Pre-release. The tray starts and finds its adapter. Changing, restoring and rollback have not been tested on real hardware, and the installer's adapter picker has not been run.

## Requirements
Windows PowerShell 5.1, the NetAdapter module, and administrator approval for each change.

## Install
1. Download or clone this folder.
2. Double-click Install.cmd. Do not run it as administrator.
3. Pick the adapter when asked. The choice is saved to config.json in %LOCALAPPDATA%\Alex-MAC-Tray.
4. Right-click the tray icon (look under the hidden icons arrow).

To supply settings for a first installation, copy config.example.json to config.json and fill in your adapter's GUID and permanent MAC address. Reinstalling keeps the installed config.json, including the selected adapter. The installer checks the configuration and adapter before asking a running tray to exit.

## Menu
- Status: adapter, link, current and factory MAC, IPv4.
- Generate and apply a new MAC. The adapter restarts. Confirm within 90 seconds or the previous setting is restored.
- Undo last change, Restore MAC from first use, Restore factory MAC.
- Start tray when I sign in.
- Open operation log.
- Diagnose Roblox connection: a read-only DNS and HTTPS comparison.

## Cautions
Restarting an adapter drops remote desktop, downloads and VPNs, and the IP address may change. Have local access for the first change. Rollback is best effort: a hung driver or power loss can prevent it. If the tray is unavailable, open Device Manager, adapter Properties, Advanced, Locally Administered Address.

## Remove
Restore the MAC you want, turn off start at sign-in, exit, then delete the shortcuts and %LOCALAPPDATA%\Alex-MAC-Tray. Saved MAC history is in %ProgramData%\Alex-MAC-Tray.
