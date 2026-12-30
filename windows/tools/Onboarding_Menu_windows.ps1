# Onboarding_Menu_windows.ps1 - interactive Windows technician menu (counterpart of macos/tools/Onboarding_Menu_mac.sh).
#
# Run (any PowerShell window; it asks for admin by itself):
#   irm https://raw.githubusercontent.com/nirli-439/n-sight_scripts/main/windows/tools/Onboarding_Menu_windows.ps1 | iex
# Or double-click windows/tools/Onboarding_Menu_windows.cmd
#
# N-central agent is downloaded from our N-central server by its task (nothing to prepare).
# Enter starts the ticked items; type numbers first to tick/untick (e.g. 3 7 10-12).
# Computer name = Jira Assets key (IA-xxx) by BIOS serial, same as the Windows USB (windows/assets/win-asset-map.tsv).
# Every task is downloaded fresh from the repo (cache-busted), checked for syntax, then run
# one at a time with a timeout - a hung installer is killed and the menu moves on.

$ErrorActionPreference = 'Continue'
$ProgressPreference = 'SilentlyContinue'

$BaseUrl = 'https://raw.githubusercontent.com/nirli-439/n-sight_scripts/main'
if ($env:NSIGHT_SCRIPTS_REPO_BASE) { $BaseUrl = $env:NSIGHT_SCRIPTS_REPO_BASE.Trim().TrimEnd('/') }
$SelfUrl = "$BaseUrl/windows/tools/Onboarding_Menu_windows.ps1"

# --- Elevate (re-launch itself as admin) ---
$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole(
    [Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin) {
    Write-Host 'Asking for Administrator rights (UAC)...'
    if ($PSCommandPath) {
        $relaunch = "-NoProfile -ExecutionPolicy Bypass -File `"$PSCommandPath`""
    } else {
        $relaunch = "-NoProfile -ExecutionPolicy Bypass -Command `"iex (irm '$SelfUrl" + "?v=$([guid]::NewGuid())')`""
    }
    try { Start-Process -FilePath powershell.exe -Verb RunAs -ArgumentList $relaunch -ErrorAction Stop }
    catch { Write-Host 'Cancelled - Administrator rights are required.' -ForegroundColor Red }
    return
}

[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
try { $Host.UI.RawUI.WindowTitle = 'Windows onboarding' } catch {}

$LogDir = "C:\logs\$(Get-Date -Format 'yyyyMMdd')"
New-Item -Path $LogDir -ItemType Directory -Force -ErrorAction SilentlyContinue | Out-Null
$LogFile = Join-Path $LogDir "Onboarding_Menu_windows_$(Get-Date -Format 'yyyyMMdd_HHmmss').log"
$Work = Join-Path $env:TEMP ('onboarding_' + [IO.Path]::GetRandomFileName())
New-Item -Path $Work -ItemType Directory -Force | Out-Null

function New-Item2 { param($Name, $Script, $Timeout, $On = $true, $Launch = $null)
    [pscustomobject]@{ Name = $Name; Script = $Script; Timeout = $Timeout; Selected = $On; Result = $(if ($On) { 'Ready' } else { 'Optional' }); Launch = $Launch; Ok = $false }
}

# Order matters: name before agent (N-central registers the PC under it), N-sight out after N-central, removals before installs, tweaks/pins last.
$Items = @(
    (New-Item2 'Computer name (IA-xxx)'    'tasks/Rename_Computer.ps1'                   60)
    (New-Item2 'N-central agent'           'tasks/Install_NCentral_Agent.ps1'            900)
    (New-Item2 'Remove old N-sight agent'  'tasks/Remove_NSight_Agent.ps1'               900)
    (New-Item2 'Remove McAfee'             'tasks/Remove_McAfee.ps1'                     600)
    (New-Item2 'Remove consumer bloat'     'tasks/Remove_Windows_Consumer_Bloat.ps1'     600)
    (New-Item2 'Remove OneDrive'           'tasks/Remove_OneDrive.ps1'                   180)
    (New-Item2 'Bitdefender'               'tasks/Install_BitdefenderAgent.ps1'          1200)
    (New-Item2 'Google Chrome'             'tasks/Install_Chrome.ps1'                    300  $true 'chrome')
    (New-Item2 'Chrome default browser'    'tasks/Enforce_Chrome_Default_Browser.ps1'    90)
    (New-Item2 'Google Drive'              'tasks/Install_GoogleDrive.ps1'               240)
    (New-Item2 'Slack'                     'tasks/Install_Slack.ps1'                     240  $true 'Slack')
    (New-Item2 'Twingate'                  'tasks/Install_Twingate.ps1'                  300)
    (New-Item2 'GCPW (Google sign-in)'     'tasks/Install_GCPW.ps1'                      240)
    (New-Item2 'Claude Desktop'            'tasks/Install_ClaudeDesktop.ps1'             600  $true 'Claude')
    (New-Item2 'Figma Desktop'             'tasks/Install_Figma.ps1'                     900  $true 'Figma')
    (New-Item2 'Claude Code + AI CLIs'     'tasks/Install_AI_Code_CLIs.ps1'              1200 $false)
    (New-Item2 'Speed & focus tweaks'      'tasks/Optimize_Windows_AI_Workstation.ps1'   900)
    (New-Item2 'Hibernate & lid close'     'tasks/Remediate_Hibernate_LidClose.ps1'      60)
    (New-Item2 'Screen lock timeout'       'tasks/Remediate_ScreenLock_Timeout.ps1'      60)
    (New-Item2 'Pin desktop apps'          'tasks/Pin_Onboarding_Apps.ps1'               120)
    (New-Item2 'OpenSSH (slow)'            'tasks/Install_OpenSSH.ps1'                   900  $false)
)

function Write-Log { param([string]$Message)
    Add-Content -Path $LogFile -Value "[$(Get-Date -Format 'HH:mm:ss')] $Message" -ErrorAction SilentlyContinue
}

function Show-Menu {
    Clear-Host
    Write-Host "Windows onboarding - $env:COMPUTERNAME" -ForegroundColor Cyan
    Write-Host ''
    for ($i = 0; $i -lt $Items.Count; $i++) {
        $it = $Items[$i]
        $color = switch -Wildcard ($it.Result) { 'Done*' { 'Green' } 'Warning*' { 'Yellow' } 'Failed*' { 'Red' } 'Timed*' { 'Red' } default { 'Gray' } }
        Write-Host ('{0,2}. [{1}] {2,-26}' -f ($i + 1), $(if ($it.Selected) { 'x' } else { ' ' }), $it.Name) -NoNewline
        Write-Host $it.Result -ForegroundColor $color
    }
    Write-Host ''
}

# '3 7 10-12' ticks/unticks those items, 'a' = all, 'n' = none. Anything else is ignored.
function Switch-Items { param([string]$Line)
    foreach ($t in ($Line -split '[\s,]+')) {
        if ($t -in 'a', 'n') { foreach ($it in $Items) { $it.Selected = ($t -eq 'a') } }
        elseif ($t -match '^(\d{1,2})(?:-(\d{1,2}))?$') {
            $from = [int]$Matches[1]; $to = if ($Matches[2]) { [int]$Matches[2] } else { $from }
            for ($k = $from; $k -le $to; $k++) {
                if ($k -ge 1 -and $k -le $Items.Count) { $Items[$k - 1].Selected = -not $Items[$k - 1].Selected }
            }
        }
    }
}

# IA key for a serial from the hashed map (sha256 of 'helfy-win:' + serial; the public file holds no serials).
function Find-AssetKey { param([string]$Serial, [string]$Map)
    if (-not $Serial) { return }
    $sha = [Security.Cryptography.SHA256]::Create()
    $hash = [BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::ASCII.GetBytes("helfy-win:$Serial"))).Replace('-', '').ToLower()
    if ($Map -match "(?m)^$hash\t(IA-\d+)\r?$") { $Matches[1] }
}

# Serial not in the map: ask. Enter = keep an IA- name, else HELFY-<serial> (same fallback as the USB).
function Read-AssetKey {
    $default = if ($env:COMPUTERNAME -match '^IA-\d+$') { $env:COMPUTERNAME }
               elseif ($Serial -and $Serial -notmatch '^(TOBEFILLED|DEFAULT|SYSTEMSERIAL|0+$|NONE)') { $n = "HELFY-$Serial"; $n.Substring(0, [Math]::Min(15, $n.Length)) }
               else { $env:COMPUTERNAME }
    Write-Host "`nSerial '$Serial' was not found in the asset map (new in Jira, or the map did not download)." -ForegroundColor Yellow
    while ($true) {
        $a = "$(Read-Host "Asset key, e.g. IA-123 [Enter = $default]")".Trim().ToUpper()
        if (-not $a) { return $default }
        if ($a -match '^IA-\d{1,12}$') { return $a }
        Write-Host 'Must look like IA-123.' -ForegroundColor Red
    }
}

# A new name is only active after a restart, and N-central should register the PC under it.
# Offers the restart and re-opens this menu at the next admin sign-in. $true = restarting.
function Invoke-RenameRestart {
    if (Get-Service -Name 'Windows Agent Service' -ErrorAction SilentlyContinue) { return $false }
    Write-Host "`nRestart now so N-central registers this PC as $($env:NEW_HOSTNAME)? Save open work first." -ForegroundColor Yellow
    if ("$(Read-Host 'The menu opens again after sign-in [Enter = restart, s = skip]')".Trim()) { return $false }
    $cmd = "powershell -NoProfile -ExecutionPolicy Bypass -Command `"while(!`$s){try{`$s=irm '$SelfUrl'}catch{sleep 5}};iex `$s`""
    try {
        Set-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\RunOnce' -Name HelfyOnboarding -Value $cmd -ErrorAction Stop
        Restart-Computer -Force -ErrorAction Stop
        return $true
    } catch { Write-Host "Restart failed: $($_.Exception.Message)" -ForegroundColor Red; return $false }
}

function Get-RemoteScript { param([string]$RelPath, [string]$Dest)
    $url = "$BaseUrl/windows/$RelPath" + "?v=$([guid]::NewGuid())"   # defeat raw.githubusercontent CDN cache
    for ($try = 1; $try -le 3; $try++) {
        try {
            Invoke-WebRequest -Uri $url -OutFile $Dest -UseBasicParsing -TimeoutSec 120 -ErrorAction Stop
            $errs = $null
            [void][System.Management.Automation.Language.Parser]::ParseFile($Dest, [ref]$null, [ref]$errs)
            if ($errs -and $errs.Count -gt 0) { throw "syntax error in $RelPath : $($errs[0].Message)" }
            return $true
        } catch {
            Write-Log "Download $RelPath attempt $try failed: $($_.Exception.Message)"
            Start-Sleep -Seconds (3 * $try)
        }
    }
    return $false
}

function Invoke-Item2 { param($It, [string]$File)
    $p = Start-Process -FilePath "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" `
        -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$File`"") -NoNewWindow -PassThru
    $null = $p.Handle   # keeps ExitCode readable after exit
    if (-not $p.WaitForExit($It.Timeout * 1000)) {
        & "$env:SystemRoot\System32\taskkill.exe" /PID $p.Id /T /F 2>&1 | Out-Null
        return 'timeout'
    }
    return $p.ExitCode
}

function Start-AsUser { param([string]$Target)
    # explorer.exe starts things un-elevated, as the signed-in user (never Chrome/Claude as admin).
    Start-Process -FilePath "$env:SystemRoot\explorer.exe" -ArgumentList "`"$Target`"" -ErrorAction SilentlyContinue
}

function Open-App { param([string]$Key)
    if ($Key -eq 'chrome') {
        foreach ($c in "$env:ProgramFiles\Google\Chrome\Application\chrome.exe", "${env:ProgramFiles(x86)}\Google\Chrome\Application\chrome.exe") {
            if (Test-Path $c) { Start-AsUser $c; return $true }
        }
        return $false
    }
    $app = Get-StartApps -ErrorAction SilentlyContinue | Where-Object { $_.Name -like "$Key*" } | Select-Object -First 1
    if ($app) { Start-AsUser "shell:AppsFolder\$($app.AppID)"; return $true }
    return $false
}

# Final agent check: N-central must run; flag an N-sight agent left from before the migration.
function Get-AgentStatus {
    $nc = Get-Service -Name 'Windows Agent Service' -ErrorAction SilentlyContinue
    $line = if ($nc -and $nc.Status -eq 'Running') { 'OK   N-central agent running' }
            elseif ($nc) { "WARN N-central agent installed but $($nc.Status)" }
            else { 'FAIL N-central agent not installed' }
    if (Get-Service -ErrorAction SilentlyContinue | Where-Object { $_.DisplayName -like 'Advanced Monitoring Agent*' }) {
        $line += "`nWARN old N-sight agent still installed - run 'Remove old N-sight agent' once N-central shows the PC"
    }
    return $line
}

function Invoke-Selected {
    $sel = @($Items | Where-Object Selected)
    if ($sel.Count -eq 0) { return }

    # Stage everything first, so a download failure is known before anything changes.
    Write-Host "`nDownloading $($sel.Count) task(s)..." -ForegroundColor Cyan
    foreach ($it in $sel) {
        $it | Add-Member -NotePropertyName File -NotePropertyValue (Join-Path $Work ([IO.Path]::GetFileName($it.Script))) -Force
        if (-not (Get-RemoteScript $it.Script $it.File)) { $it.Result = 'Failed (download)'; $it.Ok = $false }
        else { $it.Result = 'Queued' }
    }

    $n = 0
    foreach ($it in $sel) {
        $n++
        if ($it.Result -ne 'Queued') { continue }
        Write-Host "`n===== [$n/$($sel.Count)] $($it.Name) =====" -ForegroundColor Cyan
        $it.Result = 'Running'
        $code = Invoke-Item2 $it $it.File
        if ($code -is [string]) { $it.Result = "Timed out after $($it.Timeout)s"; $it.Ok = $false }
        elseif ($code -eq 0)    { $it.Result = 'Done'; $it.Ok = $true }
        elseif ($code -eq 3010) { $it.Result = 'Done - reboot needed'; $it.Ok = $true }
        elseif ($code -eq 1001) { $it.Result = 'Warning - check output'; $it.Ok = $true }
        else                    { $it.Result = "Failed (exit $code)"; $it.Ok = $false }
        Write-Host "$($it.Name): $($it.Result)"
        Write-Log "$($it.Name): $($it.Result)"
        if ($it.Script -like '*Rename_Computer.ps1' -and $it.Ok -and $env:NEW_HOSTNAME -ne $env:COMPUTERNAME) {
            $it.Result = "Done - $($env:NEW_HOSTNAME) after restart"
            if (($sel.Script -like '*Install_NCentral_Agent.ps1') -and (Invoke-RenameRestart)) { Write-Log 'Restarting for the new name'; return }
        }
    }

    # Open the work apps once, after all installs.
    foreach ($it in $sel) {
        if ($it.Ok -and $it.Launch) { if (Open-App $it.Launch) { $it.Result += ' - opened' } }
    }

    $bad = @($sel | Where-Object { -not $_.Ok })
    $summary = ($sel | ForEach-Object { "$($_.Name): $($_.Result)" }) -join "`n"
    $agent = Get-AgentStatus
    $summary += "`n`n$agent"
    Write-Log $agent
    $title = if ($bad.Count) { 'Setup finished with warnings or failures' } else { 'Setup finished' }
    Write-Log "== $title"
    try { $null = (New-Object -ComObject WScript.Shell).Popup("$summary`n`nLog: $LogFile`nTask logs: $LogDir", 120, $title, $(if ($bad.Count) { 48 } else { 64 })) } catch {}
}

# --- Main loop ---
Write-Log "Onboarding menu started on $env:COMPUTERNAME from $BaseUrl"
try {
    $Serial = ("$((Get-CimInstance Win32_BIOS -ErrorAction SilentlyContinue).SerialNumber)" -replace '[^A-Za-z0-9]', '').ToUpper()
    $map = try { Invoke-RestMethod "$BaseUrl/windows/assets/win-asset-map.tsv?v=$([guid]::NewGuid())" -TimeoutSec 60 } catch { Write-Log "Asset map: $($_.Exception.Message)" }
    $env:NEW_HOSTNAME = Find-AssetKey $Serial $map
    $Items[0].Result = if ($env:NEW_HOSTNAME) { "$($env:NEW_HOSTNAME) (from Jira)" } else { 'serial not in map - will ask' }
    while ($true) {
        Show-Menu
        Write-Host 'Enter = start | numbers = tick/untick (e.g. 3 7 10-12) | a = all | n = none | q = quit' -ForegroundColor Cyan
        $line = "$(Read-Host)".Trim()
        if ($line -eq 'q') { return }
        if ($line) { Switch-Items $line } elseif ($Items | Where-Object Selected) { break }
    }
    if ($Items[0].Selected -and -not $env:NEW_HOSTNAME) { $env:NEW_HOSTNAME = Read-AssetKey }
    Invoke-Selected
    Show-Menu
    Write-Host "Finished. Log: $LogFile  - press Enter to close" -ForegroundColor Cyan
    [void](Read-Host)
} finally {
    Remove-Item -LiteralPath $Work -Recurse -Force -ErrorAction SilentlyContinue
}
