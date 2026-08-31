<#
.SYNOPSIS
    Windows 11 Context Menu Manager (per-user / HKCU, no admin required).

.DESCRIPTION
    Data-driven, parameterized manager for Windows context menu entries.
    Everything is written under HKCU\Software\Classes -> NO admin needed
    (exception: removing the OFFICIAL Visual Studio entry, which lives in
    HKLM, is handled separately and warns when not elevated).

    KEY FEATURES
      * Cascading "Open Terminals..." menu (cmd / powershell / pwsh / git bash / wt)
      * Admin ("Run as administrator") terminal variants
      * "Open with Code" / "Open with Visual Studio"
      * "Copy as path"  (Win11 has it in the modern menu; the classic menu does NOT -> we add it)
      * Classic (Win10) <-> Modern (Win11) menu toggle
      * INSTALL MANIFEST  -> every entry we create is tracked, so Uninstall-All
        removes EXACTLY what this tool added (no orphans, ever)
      * JSON presets (declarative apply), Export/Import (.reg backup)
      * Dry-run (-WhatIf style) + logging

    On Windows 11 the modern (top) menu does NOT show classic "shell" entries;
    they live under "Show more options" (Shift+F10). Enable the Classic menu
    to bring everything to the top level.

.USAGE
    Interactive:   powershell -ExecutionPolicy Bypass -File .\ContextManager.ps1
    Scripted:      . .\ContextManager.ps1   (dot-source, then call functions)
                   Add-TerminalsMenu -Keys cmd,pwsh,gitbash -Targets bg,dir,drive,file
                   Add-CopyPath
                   Apply-Preset -Path .\presets.json -Name dev
                   Uninstall-All

.PARAMETER Apply
    Non-interactive: apply a named preset from -PresetFile and exit.
.PARAMETER Action
    Non-interactive: run one action (uninstall/status/backup/export/...) and exit.
.PARAMETER DryRun
    Show what would change without writing anything.

.EXAMPLE
    ContextManager.ps1 -Apply dev
    ContextManager.ps1 -Action uninstall
    ContextManager.ps1 -Action status -DryRun
#>

[CmdletBinding()]
param(
    [string]$Apply,
    [string]$PresetFile,
    [ValidateSet('uninstall','status','backup','export','removeofficialvs')][string]$Action,
    [switch]$DryRun
)

# =====================================================================
#  STATE
# =====================================================================
$script:DryRun  = [bool]$DryRun
$script:LogFile = Join-Path $PSScriptRoot 'ContextMenuManager.log'

# Context-menu roots (relative to HKCU). The .NET registry API treats the
# literal "*" key correctly (no PowerShell wildcard expansion).
$Roots = @{
    bg    = 'Software\Classes\Directory\Background\shell'  # empty area in a folder
    dir   = 'Software\Classes\Directory\shell'             # a folder
    drive = 'Software\Classes\Drive\shell'                 # a drive
    file  = 'Software\Classes\*\shell'                      # any file
}
$PathToken    = @{ bg = '%V'; dir = '%1'; drive = '%1'; file = '%1' }
$ManifestKey  = 'Software\ContextManager\Installed'
$ClassicClsid = 'Software\Classes\CLSID\{86ca1aa0-34aa-4e8b-a509-50c905bae2a2}'

# Native "Pin to ..." entries (removed per-user, no admin):
$PinHomeKey      = 'Software\Classes\Folder\shell\pintohome'                       # "Pin to Quick access" verb
$PinStartClsid   = '{470C0EBD-5D73-4d58-9CED-E91E22E23282}'                        # "Pin to Start" verb handler
$ShellExtBlocked = 'Software\Microsoft\Windows\CurrentVersion\Shell Extensions\Blocked'

# =====================================================================
#  CORE HELPERS  (logging + dry-run aware)
# =====================================================================

function Write-Log {
    param([string]$Message)
    $line = "{0}  {1}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Message
    try { Add-Content -LiteralPath $script:LogFile -Value $line } catch {}
}

function Set-Key {
    param([string]$Path, [hashtable]$Values)
    if ($script:DryRun) { Write-Host "  [dry-run] SET $Path" -ForegroundColor DarkGray; Write-Log "DRYRUN SET $Path"; return }
    $k = [Microsoft.Win32.Registry]::CurrentUser.CreateSubKey($Path)
    if ($Values) {
        foreach ($name in $Values.Keys) {
            $k.SetValue($name, [string]$Values[$name], [Microsoft.Win32.RegistryValueKind]::String)
        }
    }
    $k.Dispose()
    Write-Log "SET $Path"
}

function Remove-Key {
    param([string]$Path)
    if ($script:DryRun) { Write-Host "  [dry-run] DELETE $Path" -ForegroundColor DarkGray; Write-Log "DRYRUN DELETE $Path"; return }
    try { [Microsoft.Win32.Registry]::CurrentUser.DeleteSubKeyTree($Path, $false); Write-Log "DELETE $Path" } catch {}
}

function Remove-Value {
    # Delete a single named value (NOT the whole key) -- for shared keys like the
    # Shell Extensions "Blocked" list, where deleting the subtree would clobber
    # entries this tool never created.
    param([string]$Path, [string]$Name)
    if ($script:DryRun) { Write-Host "  [dry-run] DELVAL $Path :: $Name" -ForegroundColor DarkGray; Write-Log "DRYRUN DELVAL $Path :: $Name"; return }
    $k = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey($Path, $true)
    if ($k) { try { $k.DeleteValue($Name, $false) } catch {}; $k.Dispose(); Write-Log "DELVAL $Path :: $Name" }
}

function Test-Key {
    param([string]$Path)
    $k = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey($Path)
    if ($k) { $k.Dispose(); return $true }
    return $false
}

# ---- install manifest (the backbone for clean, orphan-free removal) ----
function Track-Entry {
    param([string]$Path)
    if ($script:DryRun) { return }
    $k = [Microsoft.Win32.Registry]::CurrentUser.CreateSubKey($ManifestKey)
    $k.SetValue($Path, (Get-Date -Format s), [Microsoft.Win32.RegistryValueKind]::String)
    $k.Dispose()
}
function Untrack-Entry {
    param([string]$Path)
    if ($script:DryRun) { return }
    $k = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey($ManifestKey, $true)
    if ($k) { $k.DeleteValue($Path, $false); $k.Dispose() }
}
function Get-Installed {
    $k = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey($ManifestKey)
    if (-not $k) { return @() }
    $names = $k.GetValueNames(); $k.Dispose()
    return $names
}

function Find-Exe {
    param([string[]]$Paths, [string[]]$Names)
    foreach ($p in $Paths) { if ($p -and (Test-Path -LiteralPath $p)) { return $p } }
    foreach ($n in $Names) { $c = Get-Command $n -ErrorAction SilentlyContinue; if ($c) { return $c.Source } }
    return $null
}

# =====================================================================
#  DETECTION
# =====================================================================
$pf   = $env:ProgramFiles
$pf86 = ${env:ProgramFiles(x86)}
$lad  = $env:LOCALAPPDATA

$Exe = @{
    git  = Find-Exe @("$pf\Git\git-bash.exe", "$pf86\Git\git-bash.exe", "$lad\Programs\Git\git-bash.exe") @('git-bash.exe')
    wt   = Find-Exe @("$lad\Microsoft\WindowsApps\wt.exe") @('wt.exe')
    pwsh = Find-Exe @("$pf\PowerShell\7\pwsh.exe", "$pf86\PowerShell\7\pwsh.exe") @('pwsh.exe')
    code = Find-Exe @("$lad\Programs\Microsoft VS Code\Code.exe", "$pf\Microsoft VS Code\Code.exe") @('Code.exe')
    wsl  = Find-Exe @("$env:SystemRoot\System32\wsl.exe") @('wsl.exe')
    npp  = Find-Exe @("$pf\Notepad++\notepad++.exe", "$pf86\Notepad++\notepad++.exe") @('notepad++.exe')
    sevenzip = Find-Exe @("$pf\7-Zip\7z.exe", "$pf86\7-Zip\7z.exe") @('7z.exe')
}
$devenv = $null
$vswhere = "$pf86\Microsoft Visual Studio\Installer\vswhere.exe"
if (Test-Path -LiteralPath $vswhere) { $devenv = & $vswhere -latest -prerelease -property productPath 2>$null | Select-Object -First 1 }
if (-not $devenv) { $devenv = Find-Exe @() @('devenv.exe') }
$Exe.devenv = $devenv

function Q { param($s) '"' + $s + '"' }

# =====================================================================
#  TERMINAL DEFINITIONS  ({P} -> %V or %1 per target; FileCmd opens parent)
# =====================================================================
$Terminals = @(
    @{ Key='cmd'; Label='Command Prompt'; Icon='cmd.exe'; Available=$true
       FolderCmd='cmd.exe /s /k pushd "{P}"'
       FileCmd  ='cmd.exe /s /k "for %I in ("%1") do @pushd "%~dpI""' }

    @{ Key='powershell'; Label='Windows PowerShell'; Icon='powershell.exe'; Available=$true
       FolderCmd='powershell.exe -NoExit -Command Set-Location -LiteralPath "{P}"'
       FileCmd  ='powershell.exe -NoExit -Command Set-Location -LiteralPath (Split-Path -LiteralPath "%1")' }

    @{ Key='pwsh'; Label='PowerShell 7'; Icon=$Exe.pwsh; Available=[bool]$Exe.pwsh
       FolderCmd="$(Q $Exe.pwsh) -NoExit -Command Set-Location -LiteralPath ""{P}"""
       FileCmd  ="$(Q $Exe.pwsh) -NoExit -Command Set-Location -LiteralPath (Split-Path -LiteralPath ""%1"")" }

    @{ Key='gitbash'; Label='Git Bash'; Icon=$Exe.git; Available=[bool]$Exe.git
       FolderCmd="$(Q $Exe.git) --cd=""{P}"""
       FileCmd  ="cmd.exe /c for %I in (""%1"") do start """" $(Q $Exe.git) --cd=""%~dpI""" }

    @{ Key='wt'; Label='Windows Terminal'; Icon=$Exe.wt; Available=[bool]$Exe.wt
       FolderCmd="$(Q $Exe.wt) -d ""{P}"""
       FileCmd  ="cmd.exe /c for %I in (""%1"") do start """" $(Q $Exe.wt) -d ""%~dpI""" }

    @{ Key='wsl'; Label='WSL'; Icon=$Exe.wsl; Available=[bool]$Exe.wsl
       FolderCmd="$(Q $Exe.wsl) --cd ""{P}"""
       FileCmd  ="cmd.exe /c for %I in (""%1"") do start """" $(Q $Exe.wsl) --cd ""%~dpI""" }

    # ---- Admin ("Run as administrator") variants (trigger UAC) ----
    @{ Key='cmd-admin'; Label='Command Prompt (Admin)'; Icon='cmd.exe'; Available=$true
       FolderCmd="powershell -NoProfile -WindowStyle Hidden -Command `"Start-Process cmd -ArgumentList '/k pushd \`"{P}\`"' -Verb RunAs`""
       FileCmd  ="powershell -NoProfile -WindowStyle Hidden -Command `"Start-Process cmd -ArgumentList ('/k pushd \`"' + (Split-Path -LiteralPath '%1') + '\`"') -Verb RunAs`"" }

    @{ Key='powershell-admin'; Label='Windows PowerShell (Admin)'; Icon='powershell.exe'; Available=$true
       FolderCmd="powershell -NoProfile -WindowStyle Hidden -Command `"Start-Process powershell -ArgumentList '-NoExit -Command Set-Location -LiteralPath \`"{P}\`"' -Verb RunAs`""
       FileCmd  ="powershell -NoProfile -WindowStyle Hidden -Command `"Start-Process powershell -ArgumentList ('-NoExit -Command Set-Location -LiteralPath \`"' + (Split-Path -LiteralPath '%1') + '\`"') -Verb RunAs`"" }
)

# =====================================================================
#  APP / EXTRA command templates
# =====================================================================
$App = @{
    code    = $Exe.code
    codeCmd = if ($Exe.code)   { "$(Q $Exe.code) ""{P}""" }   else { $null }
    devenv  = $Exe.devenv
    vsCmd   = if ($Exe.devenv) { "$(Q $Exe.devenv) ""{P}""" } else { $null }
    # Copy as path -> clipboard text wrapped in quotes, exactly like Win11 native.
    copyCmd = "powershell -NoProfile -WindowStyle Hidden -Command `"Set-Clipboard -Value '\`"{P}\`"'`""
}

# Editors for the "Open in Editor..." cascade. FolderOk = can open a folder.
$Editors = @(
    @{ Key='code';    Label='VS Code';        Icon=$Exe.code;   Available=[bool]$Exe.code;   FolderOk=$true;  Cmd="$(Q $Exe.code) ""{P}""" }
    @{ Key='npp';     Label='Notepad++';      Icon=$Exe.npp;    Available=[bool]$Exe.npp;    FolderOk=$false; Cmd="$(Q $Exe.npp) ""{P}""" }
    @{ Key='notepad'; Label='Notepad';        Icon='notepad.exe'; Available=$true;           FolderOk=$false; Cmd='notepad.exe "{P}"' }
    @{ Key='vs';      Label='Visual Studio';  Icon=$Exe.devenv; Available=[bool]$Exe.devenv; FolderOk=$true;  Cmd="$(Q $Exe.devenv) ""{P}""" }
)

# =====================================================================
#  CASCADING "Open Terminals..." MENU
# =====================================================================
function Add-TerminalsMenu {
    [CmdletBinding()]
    param(
        [string[]]$Keys = @('cmd', 'powershell', 'gitbash'),
        [ValidateSet('bg','dir','drive','file')][string[]]$Targets = @('bg','dir','drive')
    )
    foreach ($t in $Targets) {
        $base = "$($Roots[$t])\DevTerminals"
        Set-Key $base @{ 'MUIVerb'='Open Terminals...'; 'Icon'='cmd.exe'; 'SubCommands'='' }
        $i = 0
        foreach ($key in $Keys) {
            $term = $Terminals | Where-Object { $_.Key -eq $key }
            if (-not $term)            { Write-Warning "Unknown terminal '$key' -- skipped."; continue }
            if (-not $term.Available)  { Write-Warning "$($term.Label) not installed -- skipped."; continue }
            $i++
            $sub = ("$base\shell\{0:D2}_$($term.Key)" -f $i)
            Set-Key $sub @{ '' = $term.Label; 'Icon' = $term.Icon }
            $cmd = if ($t -eq 'file') { $term.FileCmd } else { $term.FolderCmd -replace '\{P\}', $PathToken[$t] }
            Set-Key "$sub\command" @{ '' = $cmd }
        }
        if ($i -eq 0) { Remove-Key $base }            # guard: no empty cascade
        else          { Track-Entry $base }
    }
    Write-Host "Terminals menu added for: $($Targets -join ', ')" -ForegroundColor Green
}

function Remove-TerminalsMenu {
    param([string[]]$Targets = @('bg','dir','drive','file'))
    foreach ($t in $Targets) { $p = "$($Roots[$t])\DevTerminals"; Remove-Key $p; Untrack-Entry $p }
    Write-Host "Terminals menu removed." -ForegroundColor Green
}

# =====================================================================
#  GENERIC SINGLE-ENTRY (VS Code, Visual Studio, ...)
# =====================================================================
function Add-AppEntry {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][string]$Label,
        [string]$Icon,
        [Parameter(Mandatory)][string]$Cmd,
        [ValidateSet('bg','dir','drive','file')][string[]]$Targets = @('bg','dir','drive','file')
    )
    foreach ($t in $Targets) {
        $base = "$($Roots[$t])\$Name"
        $vals = @{ '' = $Label }; if ($Icon) { $vals['Icon'] = $Icon }
        Set-Key $base $vals
        Set-Key "$base\command" @{ '' = ($Cmd -replace '\{P\}', $PathToken[$t]) }
        Track-Entry $base
    }
    Write-Host "Added '$Label' for: $($Targets -join ', ')" -ForegroundColor Green
}

function Remove-AppEntry {
    param(
        [Parameter(Mandatory)][string]$Name,
        [string[]]$Targets = @('bg','dir','drive','file')
    )
    foreach ($t in $Targets) { $p = "$($Roots[$t])\$Name"; Remove-Key $p; Untrack-Entry $p }
    Write-Host "Removed entry '$Name'." -ForegroundColor Green
}

# ---- "Open in Editor..." cascade ----
function Add-EditorsMenu {
    [CmdletBinding()]
    param(
        [string[]]$Keys = @('code','npp','notepad'),
        [ValidateSet('bg','dir','drive','file')][string[]]$Targets = @('file','dir','bg')
    )
    foreach ($t in $Targets) {
        $base = "$($Roots[$t])\OpenInEditor"
        # Generic document icon for the parent menu (not a specific editor's icon).
        Set-Key $base @{ 'MUIVerb'='Open in Editor...'; 'Icon'='shell32.dll,-70'; 'SubCommands'='' }
        $i = 0
        foreach ($key in $Keys) {
            $ed = $Editors | Where-Object { $_.Key -eq $key }
            if (-not $ed -or -not $ed.Available) { continue }
            if (($t -ne 'file') -and -not $ed.FolderOk) { continue }   # Notepad/Npp can't open folders
            $i++
            $sub = ("$base\shell\{0:D2}_$($ed.Key)" -f $i)
            Set-Key $sub @{ '' = $ed.Label; 'Icon' = $ed.Icon }
            Set-Key "$sub\command" @{ '' = ($ed.Cmd -replace '\{P\}', $PathToken[$t]) }
        }
        if ($i -eq 0) { Remove-Key $base } else { Track-Entry $base }
    }
    Write-Host "Editors menu added for: $($Targets -join ', ')" -ForegroundColor Green
}
function Remove-EditorsMenu {
    param([string[]]$Targets = @('bg','dir','drive','file'))
    foreach ($t in $Targets) { $p = "$($Roots[$t])\OpenInEditor"; Remove-Key $p; Untrack-Entry $p }
    Write-Host "Editors menu removed." -ForegroundColor Green
}

# ---- Take Ownership (elevates via UAC; locale-independent Administrators SID) ----
function Add-TakeOwnership {
    param([ValidateSet('file','dir','drive')][string[]]$Targets = @('file','dir','drive'))
    foreach ($t in $Targets) {
        $base = "$($Roots[$t])\TakeOwnership"
        Set-Key $base @{ '' = 'Take Ownership'; 'HasLUAShield' = ''; 'NoWorkingDirectory' = '' }
        $inner = if ($t -eq 'file') {
            'takeown /f \"%1\" && icacls \"%1\" /grant *S-1-5-32-544:F /c /l'
        } else {
            'takeown /f \"%1\" /r /d y && icacls \"%1\" /grant *S-1-5-32-544:F /t /c /l'
        }
        $cmd = "powershell -NoProfile -WindowStyle Hidden -Command `"Start-Process cmd -ArgumentList '/c $inner' -Verb RunAs`""
        Set-Key "$base\command" @{ '' = $cmd }
        Track-Entry $base
    }
    Write-Host "Take Ownership added for: $($Targets -join ', ')" -ForegroundColor Green
}
function Remove-TakeOwnership { Remove-AppEntry -Name 'TakeOwnership' -Targets file,dir,drive }

# ---- File Tools cascade (files): hashes / verify / unblock / name / backup ----
function Add-FileTools {
    $base = "$($Roots.file)\FileTools"
    Set-Key $base @{ 'MUIVerb'='File Tools...'; 'Icon'='imageres.dll,-5301'; 'SubCommands'='' }
    $items = @(
        @{ k='01_sha256';   l='SHA256 hash (copy)';            c='powershell -NoProfile -NoExit -Command "$h=Get-FileHash -Algorithm SHA256 -LiteralPath ''%1''; $h.Hash|Set-Clipboard; $h|Format-List Algorithm,Hash,Path; Write-Host ''SHA256 copied to clipboard.'' -ForegroundColor Green"' }
        @{ k='02_md5';      l='MD5 hash (copy)';               c='powershell -NoProfile -NoExit -Command "$h=Get-FileHash -Algorithm MD5 -LiteralPath ''%1''; $h.Hash|Set-Clipboard; $h|Format-List Algorithm,Hash,Path; Write-Host ''MD5 copied to clipboard.'' -ForegroundColor Green"' }
        @{ k='03_verify';   l='Verify checksum vs clipboard';  c='powershell -NoProfile -NoExit -Command "$c=(Get-Clipboard).Trim(); $a=switch($c.Length){32{''MD5''}40{''SHA1''}64{''SHA256''}default{''SHA256''}}; $h=(Get-FileHash -Algorithm $a -LiteralPath ''%1'').Hash; if($h -ieq $c){Write-Host (''MATCH ''+$a) -ForegroundColor Green}else{Write-Host ''NO MATCH'' -ForegroundColor Red; Write-Host (''clipboard: ''+$c); Write-Host (''file     : ''+$h)}"' }
        @{ k='04_unblock';  l='Unblock file';                  c='powershell -NoProfile -WindowStyle Hidden -Command "Unblock-File -LiteralPath ''%1''"' }
        @{ k='05_copyname'; l='Copy file name';                c='powershell -NoProfile -WindowStyle Hidden -Command "Set-Clipboard -Value (Split-Path -Leaf ''%1'')"' }
        @{ k='06_backup';   l='Quick backup (.bak)';           c='powershell -NoProfile -WindowStyle Hidden -Command "Copy-Item -LiteralPath ''%1'' -Destination ''%1.bak''"' }
    )
    foreach ($it in $items) {
        Set-Key "$base\shell\$($it.k)" @{ '' = $it.l }
        Set-Key "$base\shell\$($it.k)\command" @{ '' = $it.c }
    }
    Track-Entry $base

    # 'Copy text contents' -- standalone verb, shown ONLY for common text file types (AppliesTo query).
    $textExt = '.txt','.md','.json','.xml','.log','.ini','.cfg','.conf','.csv','.tsv','.yml','.yaml','.ps1','.psm1','.bat','.cmd','.sh','.py','.js','.ts','.cs','.java','.c','.cpp','.h','.html','.css','.sql','.env','.reg'
    $applies = ($textExt | ForEach-Object { "System.FileExtension:`"$_`"" }) -join ' OR '
    $cc = "$($Roots.file)\CopyTextContents"
    Set-Key $cc @{ '' = 'Copy text contents'; 'Icon' = 'imageres.dll,-5301'; 'AppliesTo' = $applies }
    Set-Key "$cc\command" @{ '' = 'powershell -NoProfile -WindowStyle Hidden -Command "Get-Content -Raw -LiteralPath ''%1'' | Set-Clipboard"' }
    Track-Entry $cc

    Write-Host "File Tools added (+ 'Copy text contents' for text files only)." -ForegroundColor Green
}
function Remove-FileTools {
    foreach ($p in "$($Roots.file)\FileTools", "$($Roots.file)\CopyTextContents") { Remove-Key $p; Untrack-Entry $p }
    Write-Host "File Tools removed." -ForegroundColor Green
}

# ---- Archive tools (ONLY if 7-Zip installed; Windows 11 already does ZIP natively) ----
function Add-ArchiveTools {
    if (-not $Exe.sevenzip) { Write-Warning "7-Zip not installed -- skipped. (Windows 11 already has 'Compress to ZIP' / 'Extract All' built-in.)"; return }
    $z = $Exe.sevenzip
    foreach ($t in 'file','dir') {
        $base = "$($Roots[$t])\AddToZip"
        Set-Key $base @{ '' = 'Add to ZIP (7-Zip)'; 'Icon' = $z }
        Set-Key "$base\command" @{ '' = "$(Q $z) a -tzip ""$($PathToken[$t]).zip"" ""$($PathToken[$t])""" }
        Track-Entry $base
    }
    $base = "$($Roots.file)\ExtractHere"
    Set-Key $base @{ '' = 'Extract Here (7-Zip)'; 'Icon' = $z }
    Set-Key "$base\command" @{ '' = "cmd.exe /c pushd ""%~dp1"" & $(Q $z) x ""%1"" -y" }
    Track-Entry $base
    Write-Host "Archive tools added (7-Zip)." -ForegroundColor Green
}
function Remove-ArchiveTools {
    foreach ($p in "$($Roots.file)\AddToZip", "$($Roots.dir)\AddToZip", "$($Roots.file)\ExtractHere") { Remove-Key $p; Untrack-Entry $p }
    Write-Host "Archive tools removed." -ForegroundColor Green
}

# ---- 'New' submenu file templates ----
# The 'New' menu only lists extensions that are a REGISTERED file type (have a
# ProgID with a description). For extensions that aren't registered (e.g. .md,
# .json on a fresh system) we create a minimal ProgID -- description only, no
# open command, so it does NOT change how the files open. Explorer caches the
# 'New' menu, so we restart it afterwards.
function Add-NewTemplates {
    param([hashtable]$Map = @{ '.md' = 'Markdown File'; '.ps1' = 'PowerShell Script'; '.json' = 'JSON File' })
    foreach ($e in $Map.Keys) {
        $extBase = "Software\Classes\$e"
        $crDefault = $null
        $cr = [Microsoft.Win32.Registry]::ClassesRoot.OpenSubKey($e)
        if ($cr) { $crDefault = $cr.GetValue('') }
        if (-not $crDefault) {                       # unregistered -> give it a type so 'New' shows it
            $progId = "ContextManager$e"             # e.g. ContextManager.md
            Set-Key $extBase @{ '' = $progId }
            Set-Key "Software\Classes\$progId" @{ '' = $Map[$e] }
            Track-Entry "Software\Classes\$progId"
        }
        Set-Key "$extBase\ShellNew" @{ 'NullFile' = '' }
        Track-Entry "$extBase\ShellNew"
    }
    Restart-Explorer
    Write-Host "New-file templates added: $($Map.Keys -join ', ')  (right-click empty area -> New). Explorer restarted." -ForegroundColor Green
}
function Remove-NewTemplates {
    param([string[]]$Ext = @('.md', '.ps1', '.json'))
    foreach ($e in $Ext) {
        $extBase = "Software\Classes\$e"
        Remove-Key "$extBase\ShellNew"; Untrack-Entry "$extBase\ShellNew"
        $progId = "ContextManager$e"
        if (-not $script:DryRun) {                   # if we set the ext default to our ProgID, clear it
            $k = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey($extBase, $true)
            if ($k) { if ($k.GetValue('') -eq $progId) { $k.SetValue('', '') }; $k.Dispose() }
        }
        Remove-Key "Software\Classes\$progId"; Untrack-Entry "Software\Classes\$progId"
    }
    Restart-Explorer
    Write-Host "New-file templates removed. Explorer restarted." -ForegroundColor Green
}

# ---- Custom user-defined commands from JSON (add anything without editing this script) ----
function Apply-CustomCommands {
    param([string]$Path = (Join-Path $PSScriptRoot 'custom-commands.json'))
    if (-not (Test-Path -LiteralPath $Path)) { Write-Warning "Custom commands file not found: $Path"; return }
    $cmds = Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json
    foreach ($c in @($cmds)) {
        if (-not $c.name -or -not $c.command) { Write-Warning "Skipped an entry missing 'name' or 'command'."; continue }
        $targets = if ($c.targets) { $c.targets } else { @('bg','dir') }
        Add-AppEntry -Name $c.name -Label $c.label -Icon $c.icon -Cmd $c.command -Targets $targets
    }
    Write-Host "Custom commands applied from: $Path" -ForegroundColor Green
}
function Remove-CustomCommands {
    param([string]$Path = (Join-Path $PSScriptRoot 'custom-commands.json'))
    if (-not (Test-Path -LiteralPath $Path)) { Write-Warning "File not found: $Path"; return }
    $cmds = Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json
    foreach ($c in @($cmds)) { if ($c.name) { Remove-AppEntry -Name $c.name } }
    Write-Host "Custom commands removed." -ForegroundColor Green
}

# ---- relaunch this script elevated (for admin-only actions) ----
function Restart-Elevated {
    param([string[]]$ArgList, [switch]$Wait)
    $a = @('-NoProfile','-ExecutionPolicy','Bypass','-File', ('"' + $PSCommandPath + '"')) + $ArgList
    Start-Process powershell -Verb RunAs -ArgumentList $a -Wait:$Wait
}

# ---- Copy as path ----
function Add-CopyPath {
    param([ValidateSet('bg','dir','drive','file')][string[]]$Targets = @('file','dir','drive','bg'))
    Add-AppEntry -Name 'CopyAsPath' -Label 'Copy as path' -Icon 'imageres.dll,-5302' -Cmd $App.copyCmd -Targets $Targets
}
function Remove-CopyPath { Remove-AppEntry -Name 'CopyAsPath' }

# ---- Hide native "Pin to Quick access" / "Pin to Start" (per-user, no admin) ----
#  * Pin to Quick access -> override the 'pintohome' verb with ProgrammaticAccessOnly
#    (hides it from the menu but it stays callable by APIs -> safe, fully reversible).
#  * Pin to Start         -> block its verb-handler CLSID via the per-user Shell
#    Extensions "Blocked" list (a single VALUE inside a shared key).
#  Explorer caches the context menu, so we restart it.
function Hide-PinEntries {
    param([bool]$QuickAccess = $true, [bool]$Start = $true)
    if (-not ($QuickAccess -or $Start)) { Write-Warning "Nothing selected to hide."; return }
    $done = @()
    if ($QuickAccess) { Set-Key $PinHomeKey @{ 'ProgrammaticAccessOnly' = '' }; Track-Entry $PinHomeKey; $done += 'Pin to Quick access' }
    if ($Start)       { Set-Key $ShellExtBlocked @{ $PinStartClsid = $PinStartClsid };                   $done += 'Pin to Start' }
    Restart-Explorer
    Write-Host ("Hidden: {0}. Explorer restarted." -f ($done -join ', ')) -ForegroundColor Green
}
function Show-PinEntries {
    param([bool]$QuickAccess = $true, [bool]$Start = $true)
    if (-not ($QuickAccess -or $Start)) { Write-Warning "Nothing selected to restore."; return }
    if ($QuickAccess) { Remove-Key $PinHomeKey; Untrack-Entry $PinHomeKey }
    if ($Start)       { Remove-Value $ShellExtBlocked $PinStartClsid }
    Restart-Explorer
    Write-Host "Pin entries restored. Explorer restarted." -ForegroundColor Green
}

# ---- Classic Windows Photo Viewer -- re-enable per-user (no admin) ----
#  Win10/11 hide the classic Photo Viewer, but PhotoViewer.dll is still present.
#  We (1) register Applications\photoviewer.dll so it appears in "Open with",
#  and (2) add an "Open with Photo Viewer" entry for image files -- a direct
#  launch that works regardless of the protected default-association (UserChoice)
#  mechanism. Paths are resolved literally (Set-Key writes REG_SZ, which does not
#  expand %ProgramFiles%-style tokens).
$PhotoViewerApp   = 'Software\Classes\Applications\photoviewer.dll'
$PhotoViewerEntry = 'Software\Classes\*\shell\OpenWithPhotoViewer'

function Enable-PhotoViewer {
    $dll = Join-Path $pf 'Windows Photo Viewer\PhotoViewer.dll'
    if (-not (Test-Path -LiteralPath $dll)) { Write-Warning "PhotoViewer.dll not found ($dll) -- this Windows build doesn't ship it."; return }
    $cmd = "$env:SystemRoot\System32\rundll32.exe `"$dll`", ImageView_Fullscreen %1"

    # 1) make it selectable in the "Open with" list
    Set-Key "$PhotoViewerApp\shell\open\command" @{ '' = $cmd }
    Set-Key "$PhotoViewerApp\shell\open\DropTarget" @{ 'Clsid' = '{FFE2A43C-56B9-4bf5-9A79-CC6D4285608A}' }
    Track-Entry $PhotoViewerApp

    # 2) "Open with Photo Viewer" right-click entry -- image files only
    $imgExt  = '.jpg','.jpeg','.jpe','.jfif','.png','.gif','.bmp','.dib','.tif','.tiff','.ico','.wdp'
    $applies = ($imgExt | ForEach-Object { "System.FileExtension:`"$_`"" }) -join ' OR '
    Set-Key $PhotoViewerEntry @{ '' = 'Open with Photo Viewer'; 'Icon' = $dll; 'AppliesTo' = $applies }
    Set-Key "$PhotoViewerEntry\command" @{ '' = $cmd }
    Track-Entry $PhotoViewerEntry

    Write-Host "Windows Photo Viewer enabled (Open With + image right-click entry)." -ForegroundColor Green
    Write-Host "To make it the DEFAULT: right-click an image -> Open with -> Choose another app -> Windows Photo Viewer -> Always." -ForegroundColor DarkGray
}
function Disable-PhotoViewer {
    foreach ($p in $PhotoViewerApp, $PhotoViewerEntry) { Remove-Key $p; Untrack-Entry $p }
    Write-Host "Windows Photo Viewer entries removed." -ForegroundColor Green
}

# ---- official Visual Studio (HKLM, needs admin) ----
$OfficialVsKeys = @(
    'SOFTWARE\Classes\*\shell\AnyCode'
    'SOFTWARE\Classes\Directory\shell\AnyCode'
    'SOFTWARE\Classes\Directory\Background\shell\AnyCode')

function Test-HklmKey {
    param([string]$Path)
    $k = [Microsoft.Win32.Registry]::LocalMachine.OpenSubKey($Path)
    if ($k) { $k.Dispose(); return $true }
    return $false
}

function Remove-OfficialVisualStudio {
    $present = @($OfficialVsKeys | Where-Object { Test-HklmKey $_ })
    if ($present.Count -eq 0) {
        Write-Host "No official Visual Studio entries found in HKLM -- nothing to remove." -ForegroundColor Yellow
        Write-Host "(A Visual Studio update/repair can re-create them later.)" -ForegroundColor DarkGray
        return
    }
    $admin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    if (-not $admin) {
        Write-Warning "Official VS entry is in HKLM (needs admin)."
        if ((Read-Host 'Relaunch elevated now? (Y/N)') -match '^(y|Y)') {
            try { Restart-Elevated @('-Action','removeofficialvs') -Wait }
            catch { Write-Warning "Elevation was cancelled -- nothing removed."; return }
            $left = @($OfficialVsKeys | Where-Object { Test-HklmKey $_ })
            if ($left.Count -gt 0) { Write-Warning ("Still present: " + (($left | ForEach-Object { "HKLM\$_" }) -join ', ')) }
            else { Write-Host "Verified: official Visual Studio entries removed." -ForegroundColor Green }
        }
        return
    }
    $failed = @()
    foreach ($p in $present) {
        if ($script:DryRun) { Write-Host "  [dry-run] DELETE HKLM\$p" -ForegroundColor DarkGray; Write-Log "DRYRUN DELETE HKLM\$p"; continue }
        reg delete "HKLM\$p" /f 2>$null | Out-Null
        if (Test-HklmKey $p) { $failed += $p; Write-Warning "FAILED to delete HKLM\$p"; Write-Log "FAILED DELETE HKLM\$p" }
        else { Write-Host "Deleted HKLM\$p" -ForegroundColor Green; Write-Log "DELETE HKLM\$p" }
    }
    if ($failed.Count -eq 0 -and -not $script:DryRun) {
        Write-Host "Official Visual Studio context entries removed (HKLM)." -ForegroundColor Green
        Write-Host "Note: a Visual Studio update/repair may re-create them." -ForegroundColor DarkGray
    }
}

# =====================================================================
#  CLASSIC / MODERN MENU TOGGLE
# =====================================================================
function Enable-ClassicMenu  { Set-Key "$ClassicClsid\InprocServer32" @{ '' = '' }; Restart-Explorer; Write-Host "Classic (Win10) menu enabled." -ForegroundColor Green }
function Disable-ClassicMenu { Remove-Key $ClassicClsid; Restart-Explorer; Write-Host "Modern (Win11) menu restored." -ForegroundColor Green }
function Restart-Explorer {
    if ($script:DryRun) { Write-Host "  [dry-run] restart explorer" -ForegroundColor DarkGray; return }
    Stop-Process -Name explorer -Force -ErrorAction SilentlyContinue
    Start-Sleep -Milliseconds 600
    if (-not (Get-Process -Name explorer -ErrorAction SilentlyContinue)) { Start-Process explorer.exe }
}

# =====================================================================
#  UNINSTALL-ALL  (uses the manifest -> removes ONLY what we created)
# =====================================================================
function Uninstall-All {
    param([switch]$RestoreModernMenu)
    $items = Get-Installed
    if ($items.Count -eq 0) { Write-Host "Manifest empty -- nothing tracked to remove." -ForegroundColor Yellow }
    foreach ($p in $items) { Remove-Key $p; Untrack-Entry $p }
    Remove-Value $ShellExtBlocked $PinStartClsid   # "Pin to Start" block lives in a shared key (not tracked)
    Remove-Key 'Software\ContextManager'
    if ($RestoreModernMenu) { Disable-ClassicMenu }
    Write-Host "Uninstall complete. Removed $($items.Count) tracked entr$(if($items.Count -eq 1){'y'}else{'ies'})." -ForegroundColor Green
}

# =====================================================================
#  BACKUP / EXPORT / IMPORT  (.reg via reg.exe)
# =====================================================================
function Backup-Registry {
    $dir = Join-Path $PSScriptRoot ("backup_" + (Get-Date -Format 'yyyyMMdd_HHmmss'))
    New-Item -ItemType Directory -Path $dir -Force | Out-Null
    $map = @{ dir='Directory\shell'; bg='Directory\Background\shell'; drive='Drive\shell'; file='*\shell' }
    foreach ($n in $map.Keys) { reg export "HKCU\Software\Classes\$($map[$n])" (Join-Path $dir "$n.reg") /y 2>$null | Out-Null }
    Write-Host "Backup written to: $dir" -ForegroundColor Green
}

function Export-Setup {
    param([string]$Path = (Join-Path $PSScriptRoot ("export_" + (Get-Date -Format 'yyyyMMdd_HHmmss') + ".reg")))
    $items = Get-Installed
    if ($items.Count -eq 0) { Write-Host "Nothing tracked to export." -ForegroundColor Yellow; return }
    "Windows Registry Editor Version 5.00`r`n" | Out-File -LiteralPath $Path -Encoding ASCII
    foreach ($p in $items) {
        $tmp = [IO.Path]::GetTempFileName()
        reg export "HKCU\$p" $tmp /y 2>$null | Out-Null
        if (Test-Path $tmp) {
            (Get-Content -LiteralPath $tmp | Select-Object -Skip 1) | Add-Content -LiteralPath $Path
            Remove-Item -LiteralPath $tmp -Force
        }
    }
    Write-Host "Exported $($items.Count) entries to: $Path" -ForegroundColor Green
}

function Import-Setup {
    param([Parameter(Mandatory)][string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) { Write-Warning "File not found: $Path"; return }
    reg import $Path 2>$null | Out-Null
    Write-Host "Imported: $Path" -ForegroundColor Green
}

# =====================================================================
#  JSON PRESETS  (declarative apply)
# =====================================================================
function Apply-Preset {
    param([Parameter(Mandatory)][string]$Path, [string]$Name)
    if (-not (Test-Path -LiteralPath $Path)) { Write-Warning "Preset file not found: $Path"; return }
    $json = Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json
    $preset = if ($json -is [Array]) { if ($Name) { $json | Where-Object name -eq $Name } else { $json[0] } } else { $json }
    if (-not $preset) { Write-Warning "Preset '$Name' not found."; return }
    Write-Host "Applying preset: $($preset.name)" -ForegroundColor Cyan
    Backup-Registry
    if ($preset.terminals) {
        Add-TerminalsMenu -Keys $preset.terminals.keys -Targets $preset.terminals.targets
    }
    if ($preset.copyPath) {
        Add-CopyPath -Targets $preset.copyPath.targets
    }
    foreach ($a in @($preset.apps)) {
        if (-not $a) { continue }
        $cmd = switch ($a.exe) { 'code' { $App.codeCmd } 'devenv' { $App.vsCmd } default { $a.command } }
        $icon = switch ($a.exe) { 'code' { $App.code } 'devenv' { $App.devenv } default { $a.icon } }
        if (-not $cmd) { Write-Warning "App '$($a.name)': command/exe unavailable -- skipped."; continue }
        Add-AppEntry -Name $a.name -Label $a.label -Icon $icon -Cmd $cmd -Targets $a.targets
    }
    if ($preset.hidePins) {
        $qa = if ($null -ne $preset.hidePins.quickAccess) { [bool]$preset.hidePins.quickAccess } else { $true }
        $st = if ($null -ne $preset.hidePins.start)       { [bool]$preset.hidePins.start }       else { $true }
        Hide-PinEntries -QuickAccess $qa -Start $st
    }
    if ($null -ne $preset.classicMenu) {
        if ($preset.classicMenu) { Enable-ClassicMenu } else { Disable-ClassicMenu }
    }
    Write-Host "Preset applied." -ForegroundColor Green
}

# =====================================================================
#  STATUS
# =====================================================================
function Show-Status {
    Write-Host "`n--- Detected executables ---" -ForegroundColor Cyan
    foreach ($k in 'code','devenv','git','pwsh','wt') {
        $v = $Exe[$k]; $mark = if ($v) { '[OK]' } else { '[--]' }
        $shown = if ($v) { $v } else { 'not found' }
        Write-Host ("{0} {1,-8} {2}" -f $mark, $k, $shown)
    }
    Write-Host "`n--- Tracked entries (manifest) ---" -ForegroundColor Cyan
    $items = Get-Installed
    if ($items.Count -eq 0) { Write-Host "  (none)" } else { $items | ForEach-Object { Write-Host "  $_" } }
    $cls = if (Test-Key $ClassicClsid) { 'ENABLED (Win10)' } else { 'off (Win11 modern)' }
    Write-Host "`nClassic menu: $cls"
    Write-Host "Dry-run:      $($script:DryRun)"
    Write-Host ""
}

# =====================================================================
#  INTERACTIVE MENU
# =====================================================================
function Read-YN { param($p) (Read-Host "$p (Y/N)") -match '^(y|Y)' }

# Real "press a key" wait. Unlike PowerShell's built-in Wait-Key (which uses
# Read-Host and lets you type a whole line), this reads a single keystroke.
# Falls back to Read-Host in hosts without a raw UI (e.g. ISE / redirected input).
function Wait-Key {
    Write-Host ""
    Write-Host "Press any key to continue..." -ForegroundColor DarkGray
    try { $null = $Host.UI.RawUI.ReadKey('NoEcho,IncludeKeyDown') }
    catch { $null = Read-Host }
}

function Show-Menu {
    while ($true) {
        Clear-Host
        Write-Host "=======================================================" -ForegroundColor Green
        Write-Host "        WINDOWS 11 CONTEXT MENU MANAGER (HKCU)"          -ForegroundColor Green
        $dr = if ($script:DryRun) { '  *** DRY-RUN ON ***' } else { '' }
        Write-Host "=======================================================$dr" -ForegroundColor Green
        Write-Host ""
        Write-Host "--- TERMINALS ---"
        Write-Host " 1. Build 'Open Terminals...' (choose terminals)"
        Write-Host " 2. Remove 'Open Terminals...'"
        Write-Host ""
        Write-Host "--- IDE / EXTRAS ---"
        Write-Host " 3. Add 'Open with Code'"
        Write-Host " 4. Add 'Open with Visual Studio'"
        Write-Host " 5. Remove VS Code entry"
        Write-Host " 6. Remove custom VS entry"
        Write-Host " 7. Remove OFFICIAL VS (admin)"
        Write-Host " 8. Add 'Copy as path'"
        Write-Host " 9. Remove 'Copy as path'"
        Write-Host "10. Add 'Open in Editor...'"
        Write-Host "11. Remove editor submenu"
        Write-Host "12. Add 'Take Ownership'"
        Write-Host "13. Remove 'Take Ownership'"
        Write-Host ""
        Write-Host "--- FILE TOOLS ---"
        Write-Host "14. Add 'File Tools...' (SHA256 / Unblock / Copy contents)"
        Write-Host "15. Remove 'File Tools...'"
        Write-Host "16. Add 'Archive tools' (only if 7-Zip installed)"
        Write-Host "17. Remove 'Archive tools'"
        Write-Host "18. Add 'New' file templates (.md/.ps1/.json)"
        Write-Host "19. Remove 'New' file templates"
        Write-Host ""
        Write-Host "--- CUSTOM ---"
        Write-Host "20. Apply custom commands (custom-commands.json)"
        Write-Host "21. Remove custom commands"
        Write-Host ""
        Write-Host "--- NATIVE PINS ---"
        Write-Host "28. Hide 'Pin to Quick access' + 'Pin to Start'"
        Write-Host "29. Restore native pin entries"
        Write-Host ""
        Write-Host "--- PHOTO VIEWER ---"
        Write-Host "30. Enable classic Windows Photo Viewer"
        Write-Host "31. Remove Windows Photo Viewer"
        Write-Host ""
        Write-Host "--- MENU STYLE ---"
        Write-Host "22. Enable Classic (Win10)"
        Write-Host "23. Restore Modern (Win11)"
        Write-Host ""
        Write-Host "--- PRESETS / BACKUP ---"
        Write-Host "24. Apply JSON preset"
        Write-Host "25. Export tracked setup (.reg)"
        Write-Host "26. Import setup (.reg)"
        Write-Host "27. Backup all roots"
        Write-Host ""
        Write-Host "--- UTILITIES ---"
        Write-Host " S. Status"
        Write-Host " D. Toggle dry-run"
        Write-Host " U. Uninstall-All"
        Write-Host " Q. Quit"
        Write-Host "=======================================================" -ForegroundColor Green
        $c = (Read-Host "Select").ToUpper()
        switch ($c) {
            '1' {
                $keys = @()
                foreach ($t in $Terminals) { if ($t.Available -and (Read-YN "  Include $($t.Label)?")) { $keys += $t.Key } }
                if ($keys.Count -eq 0) { Write-Warning "Nothing selected."; Wait-Key; continue }
                # Terminals only on folders / background / drive -- a terminal cannot 'cd' into a file.
                if (-not $script:DryRun) { Backup-Registry }
                Add-TerminalsMenu -Keys $keys -Targets bg,dir,drive; Wait-Key
            }
            '2'  { Remove-TerminalsMenu; Wait-Key }
            '3'  { if ($App.codeCmd) { Add-AppEntry -Name OpenWithCode -Label 'Open with Code' -Icon $App.code -Cmd $App.codeCmd -Targets bg,dir,drive,file } else { Write-Warning 'VS Code not found.' }; Wait-Key }
            '4'  { if ($App.vsCmd)  { Add-AppEntry -Name OpenWithVS -Label 'Open with Visual Studio' -Icon $App.devenv -Cmd $App.vsCmd -Targets bg,dir,drive,file } else { Write-Warning 'Visual Studio not found.' }; Wait-Key }
            '5'  { Remove-AppEntry -Name OpenWithCode; Wait-Key }
            '6'  { Remove-AppEntry -Name OpenWithVS;  Wait-Key }
            '7'  { Remove-OfficialVisualStudio; Wait-Key }
            '8'  { Add-CopyPath; Wait-Key }
            '9'  { Remove-CopyPath; Wait-Key }
            '10' { Add-EditorsMenu; Wait-Key }
            '11' { Remove-EditorsMenu; Wait-Key }
            '12' { Add-TakeOwnership; Wait-Key }
            '13' { Remove-TakeOwnership; Wait-Key }
            '14' { Add-FileTools; Wait-Key }
            '15' { Remove-FileTools; Wait-Key }
            '16' { Add-ArchiveTools; Wait-Key }
            '17' { Remove-ArchiveTools; Wait-Key }
            '18' { Add-NewTemplates; Wait-Key }
            '19' { Remove-NewTemplates; Wait-Key }
            '20' { Apply-CustomCommands; Wait-Key }
            '21' { Remove-CustomCommands; Wait-Key }
            '22' { Enable-ClassicMenu;  Wait-Key }
            '23' { Disable-ClassicMenu; Wait-Key }
            '28' { Hide-PinEntries; Wait-Key }
            '29' { Show-PinEntries; Wait-Key }
            '30' { Enable-PhotoViewer;  Wait-Key }
            '31' { Disable-PhotoViewer; Wait-Key }
            '24' { $p = Read-Host 'Preset file (default presets.json)'; if (-not $p) { $p = Join-Path $PSScriptRoot 'presets.json' }; $n = Read-Host 'Preset name (blank=first)'; Apply-Preset -Path $p -Name $n; Wait-Key }
            '25' { Export-Setup; Wait-Key }
            '26' { $p = Read-Host 'Path to .reg'; Import-Setup -Path $p; Wait-Key }
            '27' { Backup-Registry; Wait-Key }
            'S'  { Show-Status; Wait-Key }
            'D'  { $script:DryRun = -not $script:DryRun; Write-Host "Dry-run: $($script:DryRun)" -ForegroundColor Yellow; Wait-Key }
            'U'  { if (Read-YN 'Remove ALL entries this tool created?') { $rm = Read-YN 'Also restore modern menu?'; Uninstall-All -RestoreModernMenu:$rm }; Wait-Key }
            'Q'  { return }
            default { }
        }
    }
}

if ($MyInvocation.InvocationName -ne '.') {
    if ($Apply) {
        $pfile = if ($PresetFile) { $PresetFile } else { Join-Path $PSScriptRoot 'presets.json' }
        Apply-Preset -Path $pfile -Name $Apply
    }
    elseif ($Action) {
        switch ($Action) {
            'uninstall'        { Uninstall-All }
            'status'           { Show-Status }
            'backup'           { Backup-Registry }
            'export'           { Export-Setup }
            'removeofficialvs' { Remove-OfficialVisualStudio; Wait-Key }
        }
    }
    else { Show-Menu }
}
