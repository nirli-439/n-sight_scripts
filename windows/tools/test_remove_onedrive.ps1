# Fake user folders only: a OneDrive folder with files must survive Remove_OneDrive.ps1; an empty one goes.
$ErrorActionPreference = 'Stop'
$src = Get-Content "$PSScriptRoot/../tasks/Remove_OneDrive.ps1" -Raw
if ($src -match 'shutdown\.exe|Restart-Computer|accept-package-agreements') { throw 'FAIL: reboot or invalid winget flag is back' }
$ast = [System.Management.Automation.Language.Parser]::ParseInput($src, [ref]$null, [ref]$null)
$fn = $ast.Find({ $args[0] -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $args[0].Name -eq 'Remove-OneDriveFolders' }, $false).Extent.Text
$tmp = Join-Path ([IO.Path]::GetTempPath()) ([guid]::NewGuid())
try {
    New-Item "$tmp/full/OneDrive/Documents", "$tmp/empty/OneDrive" -ItemType Directory -Force | Out-Null
    Set-Content "$tmp/full/OneDrive/Documents/work.txt" 'x'
    Set-Content "$tmp/empty/OneDrive/desktop.ini" 'x'
    foreach ($v in 'ProgramData', 'ProgramFiles(x86)', 'LOCALAPPDATA', 'APPDATA') { Set-Item "env:$v" "$tmp/none" }
    function Write-Log { param($Message, $Level) "$Message" | Out-Host }
    function takeown {}
    function icacls {}
    . ([scriptblock]::Create($fn.Replace('C:\Users', $tmp)))
    Remove-OneDriveFolders
    if (-not (Test-Path "$tmp/full/OneDrive/Documents/work.txt")) { throw 'FAIL: user files deleted' }
    if (Test-Path "$tmp/empty/OneDrive") { throw 'FAIL: empty OneDrive folder kept' }
    'PASS'
} finally { Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue }
