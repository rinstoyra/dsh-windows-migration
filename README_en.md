# DSH Windows Migration Tool

This tool packages DSH NEXT data and selected workspaces from your old Windows PC into a backup folder you can move to a new PC. The backup includes sessions, attachments, settings, plugins, and API credentials stored in files. It also includes a restore script. The script reuses the original project paths when available and chooses a separate location if a destination already exists.

**Please read the usage guide before running the scripts!!**

[Chinese README](README.md) · [Usage guide (Chinese)](使用说明.md)

## Offline operation and privacy

Backup and restore run locally and work offline. The scripts make no network requests, collect no telemetry, and upload no data. The backup folder may contain API keys and session history. Store it on encrypted storage you control. If you run into a problem, review the local operation log before deciding whether to share it.

## Download and get started

1. Download the tool ZIP from the assets on the [latest release page](https://github.com/1210804389a-dev/dsh-windows-migration/releases/latest).
2. On the old PC, extract the ZIP, read the usage guide, and quit DSH NEXT from the Windows system tray. Double-click `Backup-DSH.cmd`, select the workspaces you want to migrate, and choose where to save the backup.
3. Move the entire backup folder to a local drive on the new PC. Double-click `Restore-DSH.cmd` inside it to start the restore.

Both operations show the copy progress as a percentage, the number of files copied, and the amount of data copied. The progress display updates when each file finishes copying, so a large file can take time to register. When the operation ends, the terminal prints the log location immediately above the exit prompt.

If you need to install DSH NEXT on the new PC, start with the same version you used on the old PC. [DSH NEXT 2.0.22-next release](https://github.com/anywhere-labs/dsh-desktop/releases/tag/v2.0.22-next) · [Windows portable ZIP](https://github.com/anywhere-labs/dsh-desktop/releases/download/v2.0.22-next/DSH-NEXT-2.0.22-next-x64-Portable.zip)

## Testing

Run the following command in Windows PowerShell from the source directory. The test uses synthetic data.

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\Test-Synthetic.ps1
```

**A macOS version is in development.**
