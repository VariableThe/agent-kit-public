[CmdletBinding()]
param(
  [Parameter(Mandatory = $true)][string]$FixtureParent,
  [switch]$RequireWindows
)

$ErrorActionPreference = "Stop"
$onWindows = [System.Environment]::OSVersion.Platform -eq [System.PlatformID]::Win32NT
if ($RequireWindows -and -not $onWindows) { throw "This job must run on Windows." }
$dirLink = if ($onWindows) { "Junction" } else { "SymbolicLink" }
$utf8 = [System.Text.UTF8Encoding]::new($false)
$originalScript = Join-Path (Split-Path -Parent $PSScriptRoot) "scripts/revert_hierarchy.ps1"
$syntaxTokens = $null
$syntaxErrors = $null
$null = [System.Management.Automation.Language.Parser]::ParseFile($originalScript, [ref]$syntaxTokens, [ref]$syntaxErrors)
if (@($syntaxErrors).Count -gt 0) { throw ($syntaxErrors | Out-String) }

function Require($Condition, [string]$Message) { if (-not $Condition) { throw $Message } }
function Directory([string]$Path) { $null = [System.IO.Directory]::CreateDirectory($Path); return $Path }
function Write-Fixture([string]$Path, [string]$Payload) { [System.IO.File]::WriteAllText($Path, $Payload, $utf8) }
function Read-Fixture([string]$Path) { return [System.IO.File]::ReadAllText($Path, $utf8) }
function Has-Entry([string]$Path) {
  return $null -ne (Get-Item -LiteralPath $Path -Force -ErrorAction SilentlyContinue)
}
function Backup-List([string]$Path) {
  return Get-ChildItem -LiteralPath $Path -Filter "*.bak-*-pre-revert" -File
}
function Expect-Stop([scriptblock]$Action, [string]$Label) {
  try { & $Action; $failure = $null } catch { $failure = $_ }
  Require ($null -ne $failure) "Expected the operation to stop: $Label"
  Write-Host "stopped as expected: $Label"
}

$fixtureRoot = Directory (Join-Path $FixtureParent ("agentkit-revert-fixtures-" + [guid]::NewGuid().ToString("N")))
$checkout = Directory (Join-Path $fixtureRoot "checkout")
$scripts = Directory (Join-Path $checkout "scripts")
$revert = Join-Path $scripts "revert_hierarchy.ps1"
Copy-Item -LiteralPath $originalScript -Destination $revert
$rules = Join-Path $checkout "AGENTS.md"
Write-Fixture $rules "synthetic rules"
Write-Fixture (Join-Path $checkout "install.sh") "fixture only; never executed"
$guard = Directory (Join-Path $checkout "plugins/hierarchy-guard")
$tailshare = Directory (Join-Path $checkout "plugins/tailshare")
$skillA = Directory (Join-Path $checkout "skills/sample")
$skillB = Directory (Join-Path $checkout "skills/second")
foreach ($path in @($guard, $tailshare, $skillA, $skillB)) { Write-Fixture (Join-Path $path "keep.txt") "source stays" }
$outside = Directory (Join-Path $fixtureRoot "other checkout")
Write-Fixture (Join-Path $outside "install.sh") "unrelated"
$outsideRules = Join-Path $outside "AGENTS.md"
Write-Fixture $outsideRules "unrelated rules"
$outsideSkill = Directory (Join-Path $outside "skills/external")
Write-Fixture (Join-Path $outsideSkill "keep.txt") "unrelated source stays"

$fixtureHome = Directory (Join-Path $fixtureRoot "user fixture")
$conf = Directory (Join-Path $fixtureHome ".config/opencode")
$skills = Directory (Join-Path $conf "skills")
$otherSkills = Directory (Join-Path $fixtureHome ".agents/skills")
$plugins = Directory (Join-Path $conf "plugins")
$project = Directory (Join-Path $fixtureRoot "project fixture")
$globalFile = Join-Path $conf "opencode.json"
$projectFile = Join-Path $project "opencode.json"
$untouchedFile = Join-Path $project "opencode.base.json"
$providerBytes = '"provider":{"example":{"options":{"label":"test only","time":"2024-12-01T00:00:00Z","ratio":0.0100}}}'
$retainedPlan = '"plan":{"model":"keep-user-choice","permission":"ask"}'
$initial = '{'+$providerBytes+',"model":"same-model","agents":{"bishop":{},"knight":{},'+$retainedPlan+',"monarch":{"nested":[0,{"name":"x,y"}]},"witch":{}},"agent":{"mage":{},"user-agent": {"name":"keep"}}}'
$projectInitial = '{"agent": {"monarch": {}, "knight": {}}}'
$untouched = '{ "agent": { "custom": { "model":"user" } }, "model":"keep" }'
Write-Fixture $globalFile $initial
Write-Fixture $projectFile $projectInitial
Write-Fixture $untouchedFile $untouched

$linkA = Join-Path $plugins "hierarchy-guard"
$linkB = Join-Path $plugins "tailshare"
$linkC = Join-Path $skills "sample"
$linkD = Join-Path $otherSkills "second"
$linkRules = Join-Path $conf "AGENTS.md"
$foreignSkill = Join-Path $skills "external"
$unmanagedRules = Join-Path $conf "cli.json"
$folder = Directory (Join-Path $skills "ordinary")
Write-Fixture (Join-Path $folder "keep.txt") "ordinary directory"
$null = New-Item -ItemType $dirLink -Path $linkA -Target $guard
$null = New-Item -ItemType SymbolicLink -Path $linkB -Target $tailshare
$null = New-Item -ItemType $dirLink -Path $linkC -Target $skillA
$null = New-Item -ItemType SymbolicLink -Path $linkD -Target $skillB
$null = New-Item -ItemType SymbolicLink -Path $linkRules -Target $rules
$null = New-Item -ItemType $dirLink -Path $foreignSkill -Target $outsideSkill
$null = New-Item -ItemType SymbolicLink -Path $unmanagedRules -Target $outsideRules

$dryLog = @(& $revert -UserHome $fixtureHome -Project $project -DryRun 6>&1 | ForEach-Object { $_.ToString() })
Require (@($dryLog -like "would clean legacy agent entries:*").Count -eq 2) "Dry run did not identify both config changes"
Require (@($dryLog -like "would remove link:*").Count -eq 5) "Dry run did not identify all and only owned links"
Require ((Read-Fixture $globalFile) -ceq $initial) "Dry run modified the global configuration"
Require ((Read-Fixture $projectFile) -ceq $projectInitial) "Dry run modified the project configuration"
Require (@(Backup-List $conf).Count -eq 0 -and @(Backup-List $project).Count -eq 0) "Dry run created a backup"
foreach ($link in @($linkA,$linkB,$linkC,$linkD,$linkRules)) { Require (Has-Entry $link) "Dry run removed $link" }
Write-Host "PASS dry run writes nothing"

Expect-Stop { & $revert -UserHome "relative-profile" } "non-absolute home"
Write-Fixture $projectFile '{ malformed json'
Expect-Stop { & $revert -UserHome $fixtureHome -Project $project } "invalid JSON before every mutation"
Require ((Read-Fixture $globalFile) -ceq $initial) "Invalid project changed global configuration"
Require (Has-Entry $linkA) "Invalid project removed a link"
Require (@(Backup-List $conf).Count -eq 0) "Invalid project wrote backup"
Write-Fixture $projectFile $projectInitial

$projectItem = Get-Item -LiteralPath $projectFile
$projectItem.IsReadOnly = $true
try {
  Expect-Stop { & $revert -UserHome $fixtureHome -Project $project } "read-only config before every mutation"
  Require ((Read-Fixture $globalFile) -ceq $initial) "Read-only project changed global configuration"
  Require (Has-Entry $linkA) "Read-only project removed a link"
  Require (@(Backup-List $conf).Count -eq 0) "Read-only project wrote backup"
} finally {
  $projectItem.IsReadOnly = $false
}
Write-Host "PASS preflight refuses invalid paths/configs and read-only writes"

& $revert -UserHome $fixtureHome -Project $project
$after = Read-Fixture $globalFile
$data = ConvertFrom-Json -InputObject $after
Require ($after.Contains($providerBytes)) "Provider bytes changed"
Require ($after.Contains($retainedPlan)) "User plan override changed"
Require ($data.model -ceq "same-model") "Top-level model changed"
Require (@($data.agents.PSObject.Properties).Count -eq 1 -and $data.agents.plan.permission -ceq "ask") "Legacy entries survived or unrelated data changed"
Require (($data.agent.PSObject.Properties.Name -join ",") -ceq "user-agent") "Singular agent bag incorrect"
Require ((Read-Fixture $projectFile) -ceq '{"agent": {}}') "Did not remove all legacy project entries"
Require ((Read-Fixture $untouchedFile) -ceq $untouched) "No-op project config modified"
$globalBackups = @(Backup-List $conf)
$projectBackups = @(Backup-List $project)
Require ($globalBackups.Count -eq 1 -and $projectBackups.Count -eq 1) "Unexpected number of backups"
Require ((Read-Fixture $globalBackups[0].FullName) -ceq $initial) "Global backup differs from original"
Require ((Read-Fixture $projectBackups[0].FullName) -ceq $projectInitial) "Project backup differs from original"
foreach ($link in @($linkA,$linkB,$linkC,$linkD,$linkRules)) { Require (-not (Has-Entry $link)) "Owned link not removed: $link" }
foreach ($path in @($guard, $tailshare, $skillA, $skillB)) { Require ((Read-Fixture (Join-Path $path "keep.txt")) -ceq "source stays") "Source changed: $path" }
Require (Has-Entry $foreignSkill) "An unrelated checkout's skill link was removed"
Require (Has-Entry $unmanagedRules) "A legacy name not installed by this checkout was removed"
Require ((Read-Fixture (Join-Path $folder "keep.txt")) -ceq "ordinary directory") "Ordinary directory changed"
Require ((Read-Fixture (Join-Path $outsideSkill "keep.txt")) -ceq "unrelated source stays") "Unrelated target changed"
Write-Host "PASS exact links only, backup fidelity and lossless config edits"

$ordinaryGuard = Directory $linkA
Write-Fixture (Join-Path $ordinaryGuard "keep.txt") "ordinary guard directory"
$null = New-Item -ItemType SymbolicLink -Path $linkRules -Target $outsideRules
$beforeNoop = (Get-Item -LiteralPath $globalFile).LastWriteTimeUtc
& $revert -UserHome $fixtureHome -Project $project
Require ((Read-Fixture $globalFile) -ceq $after) "Second run rewrote the global configuration"
Require ((Get-Item -LiteralPath $globalFile).LastWriteTimeUtc -eq $beforeNoop) "Second run changed timestamp"
Require (@(Backup-List $conf).Count -eq 1 -and @(Backup-List $project).Count -eq 1) "Second run added backups"
Require (Has-Entry $linkRules) "A fixed-name link from a different checkout was removed"
Require ((Read-Fixture (Join-Path $ordinaryGuard "keep.txt")) -ceq "ordinary guard directory") "A regular plugin tree was removed"
Write-Host "PASS idempotence and non-link plugin preservation"

$linkedHome = Join-Path $fixtureRoot "redirected profile"
$null = New-Item -ItemType $dirLink -Path $linkedHome -Target $fixtureHome
Expect-Stop { & $revert -UserHome $linkedHome } "redirected profile"
Require ((Read-Fixture $globalFile) -ceq $after) "Redirected profile changed its target"
Require (Has-Entry $linkRules) "Redirected profile removed a link"
Write-Host "PASS PowerShell $($PSVersionTable.PSVersion) ($($PSVersionTable.PSEdition)); only synthetic fixture files touched"
