@echo off
:: Launches the PowerShell Context Menu Manager without changing your
:: machine's execution policy (Bypass applies to this process only).
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0ContextMenuManager.ps1"
pause
