# Mocked check of the menu logic (runs on any OS, changes nothing): pwsh -NoProfile -File windows/tools/test_onboarding_menu.ps1
$ErrorActionPreference = 'Stop'
$ast = [System.Management.Automation.Language.Parser]::ParseFile("$PSScriptRoot/Onboarding_Menu_windows.ps1", [ref]$null, [ref]$null)
$ast.FindAll({ $args[0] -is [System.Management.Automation.Language.FunctionDefinitionAst] }, $false) | ForEach-Object { . ([scriptblock]::Create($_.Extent.Text)) }
. ([scriptblock]::Create(($ast.FindAll({ $args[0] -is [System.Management.Automation.Language.AssignmentStatementAst] -and "$($args[0].Left)" -eq '$Items' }, $false))[0].Extent.Text))
function Assert($ok, $what) { if (-not $ok) { throw "FAIL: $what" }; "ok   $what" }
function Ticks { ($Items | ForEach-Object { [int]$_.Selected }) -join '' }

Assert (($Items[0..2].Script -join ' ') -eq 'tasks/Rename_Computer.ps1 tasks/Install_NCentral_Agent.ps1 tasks/Remove_NSight_Agent.ps1') 'order: name, N-central, N-sight removal'
Assert (-not ($Items[0..2].Selected -contains $false)) 'those three are on by default'
foreach ($i in $Items) { Assert (Test-Path "$PSScriptRoot/../$($i.Script)") "exists: $($i.Script)" }

$before = Ticks; Switch-Items '0 99 foo 5-3 999'; Assert ((Ticks) -eq $before) 'bad input ignored'
Switch-Items 'n'; Switch-Items '1, 3-5'; Assert ((Ticks).StartsWith('1011100')) 'numbers and ranges'
Switch-Items '4'; Assert (-not $Items[3].Selected) 'untick'
Switch-Items 'a'; Assert ((Ticks) -notmatch '0') 'all'

# known sha256('helfy-win:TEST1234'), computed with Python
$map = "# header`n0000`tIA-1`nff5b5f66c01d12d812ab8a24d6063065d73ec93f92696fa083fd22240e4d1355`tIA-77`n"
Assert ((Find-AssetKey 'TEST1234' $map) -eq 'IA-77') 'serial found'
Assert (-not (Find-AssetKey 'OTHER' $map)) 'unknown serial'
Assert (-not (Find-AssetKey '' $map)) 'empty serial'
Assert (-not (Find-AssetKey 'TEST1234' $null)) 'map did not download'

$script:answers = [Collections.Queue]::new()
function Read-Host { $script:answers.Dequeue() }
$Serial = 'PF12345678'; $env:COMPUTERNAME = 'DESKTOP-1'
$answers.Enqueue(''); Assert ((Read-AssetKey) -eq 'HELFY-PF1234567') 'Enter = HELFY-serial, 15 chars'
$answers.Enqueue('bad name'); $answers.Enqueue(' ia-12 '); Assert ((Read-AssetKey) -eq 'IA-12') 'typed key, retry on bad input'
$env:COMPUTERNAME = 'IA-9'; $answers.Enqueue(''); Assert ((Read-AssetKey) -eq 'IA-9') 'Enter keeps an IA- name'

$SelfUrl = 'https://raw.githubusercontent.com/nirli-439/n-sight_scripts/main/windows/tools/Onboarding_Menu_windows.ps1'
function Get-Service { $script:svc }
function Set-ItemProperty { param($Path, $Name, $Value, $ErrorAction) $script:runonce = $Value }
function Restart-Computer { param([switch]$Force, $ErrorAction) $script:restarted = $true }
$svc = 'agent'; Assert (-not (Invoke-RenameRestart)) 'no restart offer when N-central is installed'
$svc = $null; $answers.Enqueue('s'); Assert (-not (Invoke-RenameRestart) -and -not $restarted) 'skip restart'
$answers.Enqueue(''); Assert ((Invoke-RenameRestart) -and $restarted) 'restart accepted'
Assert ($runonce.Length -le 260 -and $runonce -match '\$s=irm') "RunOnce command fits 260 chars ($($runonce.Length))"
'PASS'
