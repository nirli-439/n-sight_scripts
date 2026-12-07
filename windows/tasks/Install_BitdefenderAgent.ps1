<#
.SYNOPSIS
    Download and silently install the Bitdefender GravityZone Windows agent (setup downloader).

.DESCRIPTION
    Downloads the organization-specific setup downloader EXE from GravityZone to %TEMP% (keeping its
    original setupdownloader_[...].exe name - the package link is read from it) and runs:
    /bdparams /silent

    N-Sight "Deploy from URL" (same behavior): use the Source URL below, download to %TEMP%,
    Run File after download, parameters: /bdparams /silent

.EXECUTION
    Windows (local):  powershell -NoProfile -ExecutionPolicy Bypass -File ".\Install_BitdefenderAgent.ps1"
    Windows (repo):   iex (irm "https://raw.githubusercontent.com/nirli-439/n-sight_scripts/main/windows/tasks/Install_BitdefenderAgent.ps1")

.NOTES
    Requires: Administrator privileges
    Exit: 0 = OK, 1002 = Critical

    If the setup downloader exits with code 3, the install did not complete. Common causes are
    network or relay access (endpoint must reach your GravityZone relay / Control Center;
    firewalls often need rules such as TCP 7074 for relay communication — see Bitdefender
    GravityZone deployment and firewall documentation for your topology).

.OUTPUTS
    Exit 0    = Success (or reboot may be pending)
    Exit 1002 = Critical/Error
#>

$ErrorActionPreference = "Continue"
$ProgressPreference = "SilentlyContinue"
$ScriptName = "Install_BitdefenderAgent"
$LogDir = "C:\logs\$(Get-Date -Format 'yyyyMMdd')"
if (-not (Test-Path $LogDir)) { New-Item -Path $LogDir -ItemType Directory -Force -ErrorAction SilentlyContinue | Out-Null }
$LogFile = Join-Path $LogDir "${ScriptName}_$(Get-Date -Format 'yyyyMMdd_HHmmss').log"
$EXIT_SUCCESS = 0
$EXIT_CRITICAL = 1002
$Script:ExitCode = $EXIT_CRITICAL

# Organization package URL (GravityZone setup downloader)
$SetupUrl = "https://cloudgz.gravityzone.bitdefender.com/Packages/BSTWIN/0/setupdownloader_[aHR0cHM6Ly9jbG91ZGd6LWVjcy5ncmF2aXR5em9uZS5iaXRkZWZlbmRlci5jb20vUGFja2FnZXMvQlNUV0lOLzAvaldldkFaL2luc3RhbGxlci54bWw-bGFuZz1lbi1VUw==].exe"
# KEEP the original file name: the setupdownloader reads the company package link from the [base64] part of its
# OWN name. Renamed (e.g. BitdefenderGZ_SetupDownloader.exe) it cannot find the kit and the install fails.
$SetupName = [System.Uri]::UnescapeDataString(($SetupUrl -split '/')[-1])
$WorkDir = Join-Path $env:TEMP ("BitdefenderGZ_" + [guid]::NewGuid().ToString('N').Substring(0, 8))
$TmpPath = Join-Path $WorkDir "download.tmp"
$DownloadPath = Join-Path $WorkDir $SetupName   # contains [ ] -> only -LiteralPath / .NET APIs below

function Write-Log {
    param([string]$Message, [string]$Level = "INFO")
    $ts = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
    $line = "[$ts] [$Level] $Message"
    Write-Host $line
    Add-Content -Path $LogFile -Value $line -ErrorAction SilentlyContinue
}

if (-not ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Write-Log "Administrator privileges required" -Level "ERROR"
    Write-Host "CRITICAL: Administrator privileges required"
    exit $EXIT_CRITICAL
}

function Get-BitdefenderSetupExitHint {
    param([int]$Code)
    if ($Code -eq 3) {
        return "GravityZone setup often returns 3 when the endpoint cannot complete install over the network (relay unreachable, DNS, or firewall blocking required ports — e.g. TCP 7074 inbound on the relay from clients in common deployments). Confirm relay FQDN/IP, routing, and firewall rules. See Bitdefender GravityZone / BEST deployment troubleshooting for Windows."
    }
    return $null
}

try {
    if (Get-Service -Name 'EPSecurityService' -ErrorAction SilentlyContinue) {
        Write-Host "OK: Bitdefender already installed on $env:COMPUTERNAME"
        exit $EXIT_SUCCESS
    }

    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    [System.IO.Directory]::CreateDirectory($WorkDir) | Out-Null
    Write-Log "Downloading Bitdefender setup downloader to $WorkDir ..."
    # download to a plain name ([ ] in -OutFile is read as a wildcard by PowerShell 5.1), then rename via .NET
    $ok = $false
    try {
        Invoke-WebRequest -Uri $SetupUrl -OutFile $TmpPath -UseBasicParsing -TimeoutSec 900 -ErrorAction Stop
        $ok = $true
    } catch { Write-Log "Invoke-WebRequest failed: $_ - trying curl.exe" -Level "WARN" }
    if (-not $ok -and (Get-Command curl.exe -ErrorAction SilentlyContinue)) {
        & curl.exe -sSfgL --retry 3 --max-time 900 -o $TmpPath $SetupUrl
        $ok = ($LASTEXITCODE -eq 0)
        if (-not $ok) { Write-Log "curl.exe failed (exit $LASTEXITCODE)" -Level "ERROR" }
    }
    if (-not $ok -or -not [System.IO.File]::Exists($TmpPath) -or (New-Object System.IO.FileInfo $TmpPath).Length -lt 500KB) {
        Write-Log "Download failed or file too small" -Level "ERROR"
        Write-Host "CRITICAL: Download failed. Log: $LogFile"
        exit $EXIT_CRITICAL
    }
    [System.IO.File]::Move($TmpPath, $DownloadPath)
    $sizeMb = [math]::Round((New-Object System.IO.FileInfo $DownloadPath).Length / 1MB, 2)
    Write-Log "Downloaded ($sizeMb MB): $SetupName"

    $argStr = "/bdparams /silent"
    Write-Log "Running installer: $argStr"
    try {
        # ProcessStartInfo, not Start-Process: the [ ] in the file name must not be treated as a wildcard
        $psi = New-Object System.Diagnostics.ProcessStartInfo -Property @{ FileName = $DownloadPath; Arguments = $argStr; UseShellExecute = $false; WorkingDirectory = $WorkDir }
        $proc = [System.Diagnostics.Process]::Start($psi)
        $code = if ($proc.WaitForExit(30 * 60 * 1000)) { $proc.ExitCode } else { Write-Log "Installer still running after 30 min" -Level "WARN"; -1 }
        Write-Log "Installer exit code: $code"
        $hint = Get-BitdefenderSetupExitHint -Code $code
        if ($hint) { Write-Log $hint -Level "WARN" }
        # the downloader can exit before the agent service exists -> wait for it (max 10 min)
        $end = (Get-Date).AddMinutes(10)
        while (-not (Get-Service -Name 'EPSecurityService' -ErrorAction SilentlyContinue) -and (Get-Date) -lt $end) { Start-Sleep -Seconds 10 }
        if (Get-Service -Name 'EPSecurityService' -ErrorAction SilentlyContinue) {
            Write-Host "OK: Bitdefender agent installed on $env:COMPUTERNAME (exit $code)"
            $Script:ExitCode = $EXIT_SUCCESS
        } elseif ($code -in 3010, 1641) {
            Write-Host "OK: Bitdefender install needs a reboot on $env:COMPUTERNAME (exit $code)"
            $Script:ExitCode = $EXIT_SUCCESS
        } else {
            Write-Log "EPSecurityService not present after install (exit $code)" -Level "WARN"
            Write-Host "CRITICAL: Installer returned $code, Bitdefender service not found. Log: $LogFile"
            if ($hint) { Write-Host $hint }
        }
    } catch {
        Write-Log "Running installer failed: $_" -Level "ERROR"
        Write-Host "CRITICAL: Failed to run installer - $_"
    } finally {
        Remove-Item -LiteralPath $WorkDir -Recurse -Force -ErrorAction SilentlyContinue
    }
} catch {
    Write-Log "Script error: $_" -Level "ERROR"
    Write-Host "CRITICAL: $_ — Log: $LogFile"
}

exit $Script:ExitCode
