@echo off
REM Double-click: opens the Windows onboarding menu (it asks for admin / UAC by itself).
REM Nothing to prepare: the N-central agent is downloaded from our N-central server.
REM Same as: irm https://raw.githubusercontent.com/nirli-439/n-sight_scripts/main/windows/tools/Onboarding_Menu_windows.ps1 | iex
REM Also on the Helfy Windows USB as Helfy-Windows-Onboarding.cmd (waits for Wi-Fi first).
powershell -NoProfile -ExecutionPolicy Bypass -Command "iex (irm 'https://raw.githubusercontent.com/nirli-439/n-sight_scripts/main/windows/tools/Onboarding_Menu_windows.ps1')"
