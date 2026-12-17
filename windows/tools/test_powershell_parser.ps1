# Syntax-only helper for test_powershell_compat.py. Never executes the target scripts.
param([string[]]$Paths)
$failed = $false
foreach ($path in $Paths) {
    $errors = $null
    [void][System.Management.Automation.Language.Parser]::ParseFile($path, [ref]$null, [ref]$errors)
    foreach ($e in $errors) { Write-Host "${path}:$($e.Extent.StartLineNumber): $($e.Message)"; $failed = $true }
}
if ($failed) { exit 1 }
