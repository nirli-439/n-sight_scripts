<#
.SYNOPSIS
    Install the N-able N-central Windows agent silently (replaces the N-sight agent, 2026-12-03).
.DESCRIPTION
    Downloads WindowsAgentSetup.exe from our N-central server (ncod151.n-able.com), refuses it unless
    it carries a valid Authenticode signature from N-able Technologies, installs it for customer 1863
    and waits until the "Windows Agent Service" runs. Idempotent: exits OK when the agent already runs,
    starts the service when it is installed but stopped.

    REGISTRATION TOKEN: baked in below (same choice as the macOS and Linux tasks), expires 2026-12-21.
    Renew in N-central > Administration > Defaults > Agent and Probe Settings, replace it and push.
    Override without editing: $env:NCENTRAL_TOKEN = '...' before running.

    Exit 0 = installed / running, 1001 = installed but service not running yet, 1002 = failed.
.EXECUTION
    powershell -NoProfile -ExecutionPolicy Bypass -File .\Install_NCentral_Agent.ps1
    Onboarding menu item "N-central agent" (windows/tools/Onboarding_Menu_windows.ps1)
#>
#Requires -RunAsAdministrator
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12

$ServerURL    = 'ncod151.n-able.com'
$CustomerID   = '1863'
$Token        = if ($env:NCENTRAL_TOKEN) { $env:NCENTRAL_TOKEN.Trim() } else { 'a6ce7aad-ce48-ef60-9f78-c372f177e14d' }   # expires 2026-12-21
$TokenExpires = [datetime]'2026-12-21'
$ServiceName  = 'Windows Agent Service'
$Signer       = 'N-ABLE TECHNOLOGIES'
$Source       = "https://$ServerURL/download/current/winnt/N-central/WindowsAgentSetup.exe"
$AgentLogDir  = 'C:\ProgramData\N-able Technologies\Windows Agent\log'

$LogDir = "C:\logs\$(Get-Date -Format 'yyyyMMdd')"
New-Item -Path $LogDir -ItemType Directory -Force -ErrorAction SilentlyContinue | Out-Null
$LogFile = Join-Path $LogDir "Install_NCentral_Agent_$(Get-Date -Format 'yyyyMMdd_HHmmss').log"
function Write-Log([string]$m) { $l = "[$(Get-Date -Format 'HH:mm:ss')] $m"; Write-Host $l; Add-Content -Path $LogFile -Value $l -ErrorAction SilentlyContinue }
function Get-Agent { Get-Service -Name $ServiceName -ErrorAction SilentlyContinue }
function Wait-Running([int]$Seconds) {
    for ($i = 0; $i -lt $Seconds; $i += 5) {
        $s = Get-Agent; if ($s -and $s.Status -eq 'Running') { return $true }
        Start-Sleep -Seconds 5
    }
    $s = Get-Agent; return [bool]($s -and $s.Status -eq 'Running')
}

if ($Token -notmatch '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$') {
    Write-Host 'CRITICAL: registration token is not a valid GUID'; exit 1002
}
if (-not $env:NCENTRAL_TOKEN -and (Get-Date).Date -gt $TokenExpires) {
    Write-Log "WARNING: the baked-in registration token expired on $($TokenExpires.ToString('yyyy-MM-dd')) - the agent may not register. Renew it in N-central."
}

# Already installed?
$svc = Get-Agent
if ($svc) {
    if ($svc.Status -eq 'Running') { Write-Host 'OK: N-central agent already installed and running'; exit 0 }
    Write-Log 'Agent installed but not running - starting it'
    try { Set-Service -Name $ServiceName -StartupType Automatic; Start-Service -Name $ServiceName } catch { Write-Log "  start failed: $($_.Exception.Message)" }
    if (Wait-Running 60) { Write-Host 'OK: N-central agent started and running'; exit 0 }
    Write-Host "CRITICAL: agent is installed but will not start - uninstall 'Windows Agent' in Apps and run again (log $AgentLogDir)"
    exit 1002
}

$work = Join-Path $env:TEMP ('ncentral_' + [IO.Path]::GetRandomFileName())
New-Item -Path $work -ItemType Directory -Force | Out-Null
$exe = Join-Path $work 'WindowsAgentSetup.exe'
try {
    # Download (3 tries), then trust it only with a valid N-able signature.
    $ok = $false
    for ($try = 1; $try -le 3 -and -not $ok; $try++) {
        try {
            Write-Log "Downloading $Source (attempt $try)"
            Remove-Item $exe -Force -ErrorAction SilentlyContinue
            Invoke-WebRequest -Uri $Source -OutFile $exe -UseBasicParsing -TimeoutSec 900
            if ((Get-Item $exe).Length -lt 10MB) { throw 'file too small (error page?)' }
            $sig = Get-AuthenticodeSignature -FilePath $exe
            if ($sig.Status -ne 'Valid' -or $sig.SignerCertificate.Subject -notmatch $Signer) {
                throw "not signed by N-able (signature $($sig.Status), $($sig.SignerCertificate.Subject))"
            }
            $ok = $true
        } catch { Write-Log "  failed: $($_.Exception.Message)"; Start-Sleep -Seconds (10 * $try) }
    }
    if (-not $ok) { Write-Host 'CRITICAL: N-central agent download failed or is not signed by N-able'; exit 1002 }

    Write-Log "Installing N-central agent (customer $CustomerID)..."
    $instArgs = "/s /v`" /qn /norestart CUSTOMERID=$CustomerID CUSTOMERSPECIFIC=1 REGISTRATION_TOKEN=$Token SERVERPROTOCOL=HTTPS SERVERADDRESS=$ServerURL SERVERPORT=443`""
    $p = Start-Process -FilePath $exe -ArgumentList $instArgs -PassThru -Wait -WindowStyle Hidden
    Write-Log "Installer exit code: $($p.ExitCode)"
    if ($p.ExitCode -notin 0, 3010, 1641) { Write-Host "CRITICAL: installer exit $($p.ExitCode) (log $AgentLogDir)"; exit 1002 }

    if (Wait-Running 300) { Write-Host 'OK: N-central agent installed and running'; exit 0 }
    if (Get-Agent) { Write-Host "WARNING: installed but '$ServiceName' not running yet (log $AgentLogDir)"; exit 1001 }
    Write-Host "CRITICAL: installer finished but no '$ServiceName' (log $AgentLogDir)"
    exit 1002
} finally {
    Remove-Item $work -Recurse -Force -ErrorAction SilentlyContinue
}
