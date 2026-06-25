# win11-context-menu-tweaker

A per-user, data-driven **PowerShell** tool to add, remove, and manage Windows 11
right-click (context menu) entries — **no administrator rights required**.

Everything is written under `HKCU\Software\Classes`, every entry is tracked in an
install **manifest**, so removal is exact and leaves **no orphans**.

> On Windows 11 the *modern* (top) context menu does not show classic `shell`
> registry entries — they live under **"Show more options"** (Shift+F10).
> Use **Enable Classic Menu** to bring everything to the top level (Windows 10 style).

## Features

- **Cascading "Open Terminals…"** — Command Prompt, Windows PowerShell, PowerShell 7,
  Git Bash, Windows Terminal, WSL (+ "Run as administrator" variants). Auto-detects
  what's installed.
- **Open with Code / Visual Studio** — single entries, or a combined
  **"Open in Editor…"** submenu (VS Code, Visual Studio, Notepad++, Notepad).
- **Copy as path** — present in the Win11 modern menu but missing from the classic
  menu; copies the quoted path exactly like Windows does.
- **Take Ownership** — `takeown` + `icacls`, elevates via UAC (locale-independent
  Administrators SID).
- **File Tools** — SHA256 / MD5 hash (copy), verify checksum against clipboard,
  Unblock file, Copy file name, Quick backup (`.bak`). Plus a separate
  **Copy text contents** entry shown only for common text file types.
- **Archive tools** — only if 7-Zip is installed (Windows 11 already does ZIP natively).
- **New-file templates** — add `.md` / `.ps1` / `.json` to the right-click **New** submenu.
- **Custom commands** — define any entry in `custom-commands.json` (no script editing).
- **Hide native pins** — remove **Pin to Quick access** and **Pin to Start** from the
  context menu (per-user, no admin; fully reversible). Menu options **28** / **29**.
- **Classic Windows Photo Viewer** — re-enable the hidden legacy Photo Viewer:
  adds it to **Open with** and an **Open with Photo Viewer** entry for image files
  (per-user, no admin). Menu options **30** / **31**.
- **Classic ⇄ Modern menu toggle** (Windows 10 / Windows 11 style).
- **Install manifest + Uninstall-All** — removes exactly what this tool created.
- **JSON presets**, **Export/Import** (`.reg`), **Backup**, **Dry-run**, and **logging**.

## Usage

**Interactive menu** (easiest): double-click `Run-ContextMenuManager.cmd`.

Or from a terminal:

```powershell
powershell -ExecutionPolicy Bypass -File .\ContextMenuManager.ps1
```

**Non-interactive (CLI):**

```powershell
.\ContextMenuManager.ps1 -Apply dev        # apply a preset from presets.json
.\ContextMenuManager.ps1 -Action status    # show detected apps + installed entries
.\ContextMenuManager.ps1 -Action uninstall # remove everything this tool added
.\ContextMenuManager.ps1 -Action status -DryRun
```

**Scripted (dot-source the functions):**

```powershell
. .\ContextMenuManager.ps1
Add-TerminalsMenu -Keys cmd,pwsh,gitbash -Targets bg,dir,drive
Add-CopyPath
Apply-CustomCommands
Uninstall-All
```

## Files

| File | Purpose |
|------|---------|
| `ContextMenuManager.ps1` | Main tool (interactive menu + functions) |
| `Run-ContextMenuManager.cmd` | Launcher (sets `-ExecutionPolicy Bypass` for this process only) |
| `presets.json` | Declarative setups (`dev`, `minimal`) |
| `custom-commands.json` | Your own context-menu entries (with `{P}` path token) |

## Notes

- **No admin** for normal use. The only exception is removing the *official*
  Visual Studio entry (lives in HKLM) — the tool offers to relaunch elevated.
- Adding the **New** templates and toggling the **Classic/Modern** menu restart
  Explorer (open windows briefly close and reopen — this is expected).
- All write/delete operations are logged to `ContextMenuManager.log`.

## License

MIT
