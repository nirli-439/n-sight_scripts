<#
.SYNOPSIS
    Removes consumer Windows apps from a business laptop.
.DESCRIPTION
    Removes Xbox apps, the built-in New Outlook app, and selected consumer apps
    for existing users and future profiles. Keeps Microsoft Store and core apps.
    Also uninstalls the Brave browser (its profile data stays on disk). A copy installed
    only for another Windows user cannot be removed from here and is reported as a warning.
.EXECUTION
    iex (irm "https://raw.githubusercontent.com/nirli-439/n-sight_scripts/main/windows/tasks/Remove_Windows_Consumer_Bloat.ps1")
.NOTES
    Exit: 0=OK, 1001=WARNING, 1002=CRITICAL
#>
#Requires -RunAsAdministrator
#Requires -Version 5.1
$ErrorActionPreference = "Stop"

$EXIT_SUCCESS = 0
$EXIT_WARNING = 1001
$EXIT_CRITICAL = 1002
$Targets = @(
    "Microsoft.GamingApp",
    "Microsoft.XboxApp",
    "Microsoft.XboxGameOverlay",
    "Microsoft.XboxGamingOverlay",
    "Microsoft.XboxIdentityProvider",
    "Microsoft.XboxSpeechToTextOverlay",
    "Microsoft.OutlookForWindows",
    "Microsoft.MicrosoftSolitaireCollection",
    "Microsoft.GetHelp",
    "Microsoft.Getstarted",
    "Microsoft.People",
    "Microsoft.WindowsFeedbackHub",
    "Microsoft.WindowsMaps",
    "Microsoft.YourPhone",
    "Microsoft.ZuneMusic",
    "Microsoft.ZuneVideo",
    "Microsoft.BingNews",
    "Microsoft.BingWeather",
    "Microsoft.MicrosoftOfficeHub"
)

try {
    $removed = @()
    $failed = @()

    foreach ($target in $Targets) {
        Get-AppxPackage -AllUsers -Name $target -ErrorAction SilentlyContinue | ForEach-Object {
            try {
                Remove-AppxPackage -Package $_.PackageFullName -AllUsers -ErrorAction Stop
                $removed += $_.Name
            }
            catch {
                $failed += $_.Name
            }
        }

        Get-AppxProvisionedPackage -Online -ErrorAction SilentlyContinue |
            Where-Object { $_.DisplayName -eq $target } |
            ForEach-Object {
                try {
                    Remove-AppxProvisionedPackage -Online -PackageName $_.PackageName -ErrorAction Stop | Out-Null
                    $removed += $_.DisplayName
                }
                catch {
                    $failed += $_.DisplayName
                }
            }
    }

    # Brave: its own silent uninstaller, all-users install first, then the current user's.
    $braveApp = "BraveSoftware\Brave-Browser\Application"
    Get-Process -Name brave -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
    foreach ($root in $env:ProgramFiles, ${env:ProgramFiles(x86)}, $env:LOCALAPPDATA) {
        $exe = "$root\$braveApp\brave.exe"
        if (-not (Test-Path -LiteralPath $exe)) { continue }
        try {
            $setup = Get-Item "$root\$braveApp\*\Installer\setup.exe" | Sort-Object LastWriteTime | Select-Object -Last 1
            if (-not $setup) { throw "uninstaller not found" }
            $argList = "--uninstall --force-uninstall"
            if ($root -ne $env:LOCALAPPDATA) { $argList += " --system-level" }
            $p = Start-Process -FilePath $setup.FullName -ArgumentList $argList -PassThru
            if (-not $p.WaitForExit(120000)) { $p.Kill(); throw "uninstaller timed out" }
            for ($i = 0; $i -lt 30 -and (Test-Path -LiteralPath $exe); $i++) { Start-Sleep -Seconds 1 }
            if (Test-Path -LiteralPath $exe) { throw "still installed" }
            $removed += "Brave"
        }
        catch { $failed += "Brave ($($_.Exception.Message))" }
    }
    Get-Item "C:\Users\*\AppData\Local\$braveApp\brave.exe" -ErrorAction SilentlyContinue |
        Where-Object { $_.FullName -notlike "$env:LOCALAPPDATA\*" } |
        ForEach-Object { $failed += "Brave is installed for $($_.FullName.Split('\')[2]) only - uninstall it signed in as that user" }

    $remaining = Get-AppxPackage -AllUsers -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -in $Targets } |
        Select-Object -ExpandProperty Name -Unique

    if ($remaining) {
        Write-Host "WARNING: Removed $($removed.Count) packages; still present: $($remaining -join ', '); errors: $($failed -join ', ')"
        exit $EXIT_WARNING
    }
    if ($failed) {
        Write-Host "WARNING: Removed $($removed.Count) packages; errors: $($failed -join ', ')"
        exit $EXIT_WARNING
    }

    Write-Host "OK: Business laptop cleanup complete. Removed $($removed.Count) packages."
    exit $EXIT_SUCCESS
}
catch {
    Write-Host "CRITICAL: Business laptop cleanup failed - $($_.Exception.Message)"
    exit $EXIT_CRITICAL
}
