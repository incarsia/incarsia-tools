# Windows Storage Manager

A PowerShell tool for reviewing disk usage and optionally reclaiming space on Windows 10, Windows 11, and Windows Server.

## Features

- Reports usage across Windows system files, user files, virtualization, AI model caches, developer caches, and browser/app caches.
- Provides a read-only analysis mode by default.
- Offers interactive cleanup prompts when run with `-Clean`.
- Uses Windows environment variables for user and system paths.

## Requirements

- Windows 10, Windows 11, or Windows Server
- Windows PowerShell 5.1 or later
- Optional: WSL, Docker, Ollama, DISM, and common developer tools for their related checks

## Usage

Run a read-only analysis first:

```powershell
.\Manage-Storage.ps1
```

Review the report, then run the interactive cleanup wizard:

```powershell
.\Manage-Storage.ps1 -Clean
```

You can limit the cleanup wizard to one category:

```powershell
.\Manage-Storage.ps1 -Clean -Category User
.\Manage-Storage.ps1 -Clean -Category AI
```

Categories are `System`, `User`, `Virtualization`, `AI`, `Dev`, and `All`.

## Parameters

| Parameter | Default | Description |
| --- | --- | --- |
| `-Analyze` | Enabled | Runs the non-destructive analysis report. |
| `-Clean` | Disabled | Shows the report, then opens the cleanup wizard. |
| `-Category` | `All` | Limits analysis and cleanup to one category. |
| `-AutoConfirm` | Disabled | Skips cleanup prompts. Use only after reviewing the script and the exact cleanup actions. |

## Safety

Read the script before running it. Cleanup can permanently remove temporary files, duplicate downloads, application caches, local AI model weights, Docker data, and other selected files. The script's prompts describe each action. Review each prompt and the displayed paths before continuing.

Avoid `-AutoConfirm` for normal use: it skips the interactive checks. Make a backup of important data first. System cleanup tasks may require an elevated PowerShell session.

This tool is provided as-is. Review its behavior on your Windows version before using cleanup options.


