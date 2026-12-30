<#
.SYNOPSIS
    Remove the old N-able N-sight agent ("Advanced Monitoring Agent") after the move to N-central.
.DESCRIPTION
    Windows counterpart of macos/tasks/Remove_NSight_Agent_mac.sh, for the N-sight -> N-central migration.

    SAFETY: refuses to run unless the N-central "Windows Agent Service" is running, so a PC is never
    left without a monitoring agent. Override (e.g. a PC being retired): $env:NSIGHT_REMOVE_FORCE = '1'.

    Only touches uninstall entries named "Advanced Monitoring Agent*" (incl. "... GP"). Never touches
    the N-central "Windows Agent", Take Control, or Bitdefender. Uses the vendor uninstaller silently
    (Inno Setup unins*.exe /VERYSILENT, or msiexec /x /qn), then verifies service + winagent.exe are gone.

    Exit 0 = removed / was not installed, 1001 = uninstaller ran but parts remain, 1002 = refused or failed.
.EXECUTION
    powershell -NoProfile -ExecutionPolicy Bypass -File .\Remove_NSight_Agent.ps1
    Onboarding menu item "Remove old N-sight agent" (on by default; windows/tools/Onboarding_Menu_windows.ps1)
#>
#Requires -RunAsAdministrator
$ErrorActionPreference = 'Continue'
$ProgressPreference = 'SilentlyContinue'

$NCentralService = 'Windows Agent Service'
$NSightService   = 'Advanced Monitoring Agent'

$LogDir = "C:\logs\$(Get-Date -Format 'yyyyMMdd')"
New-Item -Path $LogDir -ItemType Directory -Force -ErrorAction SilentlyContinue | Out-Null
$LogFile = Join-Path $LogDir "Remove_NSight_Agent_$(Get-Date -Format 'yyyyMMdd_HHmmss').log"
function Write-Log([string]$m) { $l = "[$(Get-Date -Format 'HH:mm:ss')] $m"; Write-Host $l; Add-Content -Path $LogFile -Value $l -ErrorAction SilentlyContinue }

function Get-NSightEntries {
    $keys = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*',
            'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*'
    Get-ItemProperty -Path $keys -ErrorAction SilentlyContinue |
        Where-Object { $_.DisplayName -like 'Advanced Monitoring Agent*' -and ($_.UninstallString -or $_.QuietUninstallString) }
}
function Get-NSightLeftovers {
    $left = @()
    if (Get-Service -ErrorAction SilentlyContinue | Where-Object { $_.Name -like "$NSightService*" -or $_.DisplayName -like "$NSightService*" }) { $left += 'service' }
    foreach ($root in $env:ProgramFiles, ${env:ProgramFiles(x86)}) {
        if ($root -and (Get-ChildItem -Path $root -Filter 'Advanced Monitoring Agent*' -Directory -ErrorAction SilentlyContinue |
                        Where-Object { Test-Path (Join-Path $_.FullName 'winagent.exe') })) { $left += "winagent.exe in $root"; break }
    }
    if (Get-NSightEntries) { $left += 'uninstall entry' }
    return $left
}

# 1. Nothing to do?
if (-not (Get-NSightLeftovers)) { Write-Log 'OK: N-sight agent is not installed'; exit 0 }

# 2. Never leave the PC unmanaged.
$nc = Get-Service -Name $NCentralService -ErrorAction SilentlyContinue
if (-not ($nc -and $nc.Status -eq 'Running')) {
    if ($env:NSIGHT_REMOVE_FORCE -eq '1') { Write-Log 'WARNING: N-central agent is not running - removing N-sight anyway (NSIGHT_REMOVE_FORCE=1)' }
    else {
        Write-Log "CRITICAL: N-central agent ('$NCentralService') is not running. Install N-central first (menu item 2), check the PC shows up in N-central, then run this again."
        exit 1002
    }
} else { Write-Log 'N-central agent is running - safe to remove N-sight' }

# 3. Run each vendor uninstaller silently.
foreach ($e in @(Get-NSightEntries)) {
    $cmd = if ($e.QuietUninstallString) { $e.QuietUninstallString } else { $e.UninstallString }
    Write-Log "Uninstalling '$($e.DisplayName)' $($e.DisplayVersion)"
    if ($cmd -match '(?i)msiexec' -and $cmd -match '(\{[0-9A-Fa-f-]{36}\})') {
        $file = "$env:SystemRoot\System32\msiexec.exe"; $argList = "/x $($Matches[1]) /qn /norestart"
    } elseif ($cmd -match '^\s*"([^"]+)"\s*(.*)$' -or $cmd -match '^\s*(\S+\.exe)\s*(.*)$') {
        $file = $Matches[1]; $argList = $Matches[2]
        if ($file -match '(?i)unins\d*\.exe$' -and $argList -notmatch '(?i)/VERYSILENT') { $argList = "$argList /VERYSILENT /SUPPRESSMSGBOXES /NORESTART".Trim() }
    } else { Write-Log "  cannot parse uninstall command: $cmd"; continue }
    if (-not (Test-Path -LiteralPath $file)) { Write-Log "  uninstaller missing: $file"; continue }
    Write-Log "  $file $argList"
    try {
        $p = Start-Process -FilePath $file -ArgumentList $argList -WindowStyle Hidden -PassThru -ErrorAction Stop
        $null = $p.Handle
        if (-not $p.WaitForExit(600000)) { Write-Log '  uninstaller still running after 10 min - stopping it'; $p.Kill() }
        else { Write-Log "  exit $($p.ExitCode)" }
    } catch { Write-Log "  failed: $($_.Exception.Message)" }
}

# 4. Verify (the uninstaller can finish a little after its process exits).
for ($i = 0; $i -lt 120; $i += 5) { if (-not (Get-NSightLeftovers)) { break }; Start-Sleep -Seconds 5 }
$left = @(Get-NSightLeftovers)
if ($left.Count -eq 0) { Write-Log 'OK: N-sight agent removed. Delete the device in the N-sight dashboard so it stops being billed.'; exit 0 }
Write-Log "WARNING: N-sight parts remain: $($left -join ', '). Restart and run again, or uninstall 'Advanced Monitoring Agent' in Settings > Apps."
exit 1001
