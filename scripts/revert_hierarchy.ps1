<#
.SYNOPSIS
  Clean known legacy hierarchy agent entries and this checkout's links.
.DESCRIPTION
  Run this script from the permanent Agent Kit checkout that supplied the
  links. Use -DryRun first. In addition to the global config, -Project accepts
  an absolute local folder with opencode.json / opencode.base.json.

  Only known legacy agent names are removed. Plan/build overrides, other
  agents, providers, models, credentials and all other JSON are kept.
  Changed configs receive an atomic, uniquely named backup before replacement.
  Ordinary files, directory trees, unrelated links and other checkouts are
  never deleted. Review effective permissions before retiring Hierarchy Guard.
#>
[CmdletBinding()]
param(
  [string]$UserHome = $(if ($env:USERPROFILE) { $env:USERPROFILE } else { $HOME }),
  [string]$Project = "",
  [switch]$DryRun
)

$ErrorActionPreference = "Stop"
$onWindows = [System.Environment]::OSVersion.Platform -eq [System.PlatformID]::Win32NT
$pathComparison = if ($onWindows) { [StringComparison]::OrdinalIgnoreCase } else { [StringComparison]::Ordinal }
$utf8 = [System.Text.UTF8Encoding]::new($false, $true)
$hierarchyAgents = @("monarch", "bishop", "knight", "mercenary", "witch", "mage", "grand-bishop", "knight-commander")
$jsonToken = [regex]::new('\G[ \t\r\n]*(?<token>"(?:[^"\\\x00-\x1f]|\\(?:["\\/bfnrt]|u[0-9A-Fa-f]{4}))*"|[{}\[\],:]|true|false|null|-?(?:0|[1-9][0-9]*)(?:\.[0-9]+)?(?:[eE][+-]?[0-9]+)?)',
    [System.Text.RegularExpressions.RegexOptions]::CultureInvariant, [TimeSpan]::FromSeconds(1))

function Get-LocalPath([string]$Path) {
  if ([string]::IsNullOrWhiteSpace($Path)) { throw "An absolute local path is required." }
  if ($onWindows) {
    if ($Path -notmatch '^[A-Za-z]:[\\/]' -or $Path.Substring(2) -match '[<>:"|?*\x00-\x1f]') {
      throw "Use an absolute path on a local drive: $Path"
    }
    foreach ($part in ($Path.Substring(3) -split '[\\/]')) {
      if ($part -match '[. ]$|^(?:CON|PRN|AUX|NUL|COM[1-9\u00b9\u00b2\u00b3]|LPT[1-9\u00b9\u00b2\u00b3])(?:\.|$)') {
        throw "Ambiguous or unsupported path component: $Path"
      }
    }
  } elseif (-not $Path.StartsWith("/") -or $Path.StartsWith("//") -or $Path -match '(?:^|/)\.{1,2}(?:/|$)') {
    throw "Use an absolute local path without relative components: $Path"
  }
  $full = [System.IO.Path]::GetFullPath($Path)
  $root = [System.IO.Path]::GetPathRoot($full)
  if ($onWindows -and [System.IO.DriveInfo]::new($root).DriveType -ne [System.IO.DriveType]::Fixed) {
    throw "Path is not on a fixed local drive: $Path"
  }
  if ($full.Length -gt $root.Length) {
    $full = $full.TrimEnd([char[]]@([System.IO.Path]::DirectorySeparatorChar, [System.IO.Path]::AltDirectorySeparatorChar))
  }
  return $full
}

function Test-Reparse($Item) {
  return [bool]($Item.Attributes -band [System.IO.FileAttributes]::ReparsePoint)
}

function Get-DirectItem([string]$Path, [switch]$AllowLinkLeaf) {
  # Inspect every component before entering it. Do not follow redirected
  # parents to a different configuration tree or enumerate linked directories.
  $full = Get-LocalPath $Path
  $root = [System.IO.Path]::GetPathRoot($full)
  $separators = [char[]]@([System.IO.Path]::DirectorySeparatorChar, [System.IO.Path]::AltDirectorySeparatorChar)
  $components = @($full.Substring($root.Length).Split($separators, [StringSplitOptions]::RemoveEmptyEntries))
  $cursor = $root
  for ($i = -1; $i -lt $components.Count; $i++) {
    if ($i -ge 0) { $cursor = [System.IO.Path]::Combine($cursor, $components[$i]) }
    try {
      $item = Get-Item -LiteralPath $cursor -Force -ErrorAction Stop
    } catch [System.Management.Automation.ItemNotFoundException] {
      return $null
    }
    $isLeaf = $i -eq ($components.Count - 1)
    if ((Test-Reparse $item) -and (-not $isLeaf -or -not $AllowLinkLeaf)) {
      throw "Refusing a redirected filesystem path: $cursor"
    }
    if (-not $isLeaf -and -not $item.PSIsContainer) { throw "Expected a directory: $cursor" }
  }
  return $item
}

function Get-RealDirectory([string]$Path) {
  $full = Get-LocalPath $Path
  if ($full -eq [System.IO.Path]::GetPathRoot($full)) { throw "A specific folder, not a drive root, is required: $full" }
  $item = Get-DirectItem $full
  if (-not $item -or -not $item.PSIsContainer) { throw "Expected an existing ordinary directory: $full" }
  return $full
}

function Find-OwnedLink([string]$Path, [string]$Expected, [bool]$Directory) {
  $item = Get-DirectItem $Path -AllowLinkLeaf
  if (-not $item -or -not (Test-Reparse $item) -or $item.LinkType -notin @("SymbolicLink", "Junction")) {
    return $null
  }
  $targets = @(if ($item.PSObject.Properties["LinkTarget"] -and $item.LinkTarget) { $item.LinkTarget } else { $item.Target })
  if ($targets.Count -ne 1 -or -not $targets[0]) { return $null }

  # The installer creates absolute links. Do not interpret other link text or
  # probe the destination of an unrelated link. An exact target plus this
  # checkout's ordinary source is required, not marker files in another tree.
  $target = [string]$targets[0]
  if ($onWindows -and $target.StartsWith('\??\', [StringComparison]::Ordinal)) { $target = $target.Substring(4) }
  if ($onWindows -and $target.StartsWith('\\?\', [StringComparison]::Ordinal)) { $target = $target.Substring(4) }
  if (-not [string]::Equals($target, $Expected, $pathComparison)) { return $null }

  $source = Get-DirectItem $Expected
  if (-not $source -or [bool]$source.PSIsContainer -ne $Directory -or [bool]$item.PSIsContainer -ne $Directory) {
    return $null
  }
  return [PSCustomObject]@{ Path = $Path; Expected = $Expected; Directory = $Directory }
}

function Remove-OwnedLink($Link) {
  if (-not (Find-OwnedLink $Link.Path $Link.Expected $Link.Directory)) {
    throw "Link changed after inspection: $($Link.Path)"
  }
  if ($Link.Directory) {
    [System.IO.Directory]::Delete($Link.Path, $false)
  } else {
    [System.IO.File]::Delete($Link.Path)
  }
  if (Get-DirectItem $Link.Path -AllowLinkLeaf) { throw "Could not remove link: $($Link.Path)" }
  Write-Host "removed link: $($Link.Path)"
}

function Get-JsonTokens([string]$Raw, [string]$Path) {
  $offset = 0
  while ($offset -lt $Raw.Length) {
    $match = $jsonToken.Match($Raw, $offset)
    if (-not $match.Success) {
      if ($Raw.Substring($offset) -match '\A[ \t\r\n]*\z') { return }
      throw "Not a supported JSON file: $Path"
    }
    $match.Groups["token"]
    $offset += $match.Length
  }
}

function Get-JsonMembers([object[]]$Tokens, [int]$Open) {
  $names = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
  $i = $Open + 1
  while ($i -lt $Tokens.Count -and $Tokens[$i].Value -ne "}") {
    $token = $Tokens[$i]
    if (-not $token.Value.StartsWith('"') -or $Tokens[$i + 1].Value -ne ":") { throw "Expected a JSON property." }
    $name = (ConvertFrom-Json -InputObject ('{"name":' + $token.Value + '}') -ErrorAction Stop).name
    if ($name -isnot [string] -or -not $names.Add($name)) { throw "Ambiguous JSON property." }
    $value = $i + 2
    $i = $value
    if ($Tokens[$i].Value -in @("{", "[")) {
      $depth = 0
      do {
        if ($i -ge $Tokens.Count) { throw "Unclosed JSON object or array." }
        if ($Tokens[$i].Value -in @("{", "[")) { $depth++ }
        if ($Tokens[$i].Value -in @("}", "]")) { $depth-- }
        $i++
      } while ($depth -gt 0)
    } else {
      $i++
    }
    $end = $Tokens[$i - 1].Index + $Tokens[$i - 1].Length
    [PSCustomObject]@{ Name = $name; Start = $token.Index; End = $end; Value = $value }
    if ($Tokens[$i].Value -eq "}") { return }
    if ($Tokens[$i].Value -ne ",") { throw "Expected a JSON property separator." }
    $i++
  }
}

function Plan-Config([string]$Path) {
  $file = Get-DirectItem $Path
  if (-not $file) { return $null }
  if ($file.PSIsContainer -or $file.Length -gt 1048576) { throw "Expected a JSON file of at most 1 MiB: $Path" }

  $original = [System.IO.File]::ReadAllBytes($Path)
  if ($original.Length -gt 1048576) { throw "Configuration changed size during inspection: $Path" }
  $raw = $utf8.GetString($original)
  $bom = ""
  if ($raw.Length -gt 0 -and $raw[0] -eq [char]0xFEFF) { $bom = $raw.Substring(0, 1); $raw = $raw.Substring(1) }
  $tokens = @(Get-JsonTokens $raw $Path)
  if ($tokens.Count -lt 2 -or $tokens[0].Value -ne "{" -or $tokens[-1].Value -ne "}") { throw "Expected a JSON object: $Path" }
  # Validate the document. Do not reserialize settings, which could alter
  # values (timestamps, numeric spellings, etc.) or user formatting.
  $null = ConvertFrom-Json -InputObject $raw -ErrorAction Stop

  $edits = @(foreach ($bag in @(Get-JsonMembers $tokens 0)) {
    if ($bag.Name -cnotin @("agent", "agents")) { continue }
    if ($tokens[$bag.Value].Value -ne "{") { throw "Expected an object for '$($bag.Name)': $Path" }
    $entries = @(Get-JsonMembers $tokens $bag.Value)
    $i = 0
    while ($i -lt $entries.Count) {
      if ($entries[$i].Name -cnotin $hierarchyAgents) { $i++; continue }
      $start = $i
      while ($i -lt $entries.Count -and $entries[$i].Name -cin $hierarchyAgents) { $i++ }
      $from = $entries[$start].Start
      $to = $entries[$i - 1].End
      if ($i -lt $entries.Count) { $to = $entries[$i].Start }
      elseif ($start -gt 0) { $from = $entries[$start - 1].End }
      [PSCustomObject]@{ Start = $from; Length = $to - $from }
    }
  })
  if ($edits.Count -eq 0) { return $null }
  if ($file.IsReadOnly) { throw "Configuration is read-only: $Path" }
  if (-not $DryRun) {
    $access = [System.IO.FileShare]::ReadWrite -bor [System.IO.FileShare]::Delete
    $probe = [System.IO.File]::Open($Path, [System.IO.FileMode]::Open, [System.IO.FileAccess]::ReadWrite, $access)
    $probe.Dispose()
  }

  $updated = $raw
  foreach ($edit in @($edits | Sort-Object Start -Descending)) {
    $updated = $updated.Remove($edit.Start, $edit.Length)
  }
  $null = ConvertFrom-Json -InputObject $updated -ErrorAction Stop
  return [PSCustomObject]@{
    Path = $Path
    Before = [Convert]::ToBase64String($original)
    After = $utf8.GetBytes($bom + $updated)
  }
}

function Write-Config($Plan) {
  $file = Get-DirectItem $Plan.Path
  if (-not $file -or $file.PSIsContainer -or $file.IsReadOnly -or $file.Length -gt 1048576 -or
      [Convert]::ToBase64String([System.IO.File]::ReadAllBytes($Plan.Path)) -cne $Plan.Before) {
    throw "Configuration changed after inspection: $($Plan.Path)"
  }
  $stamp = [DateTime]::UtcNow.ToString("yyyyMMdd-HHmmss-fff") + "-" + [guid]::NewGuid().ToString("N").Substring(0, 8)
  $backup = "$($Plan.Path).bak-$stamp-pre-revert"
  $stage = "$($Plan.Path).tmp-$stamp-revert"
  $created = $false
  try {
    $stream = [System.IO.File]::Open($stage, [System.IO.FileMode]::CreateNew)
    $created = $true
    try { $stream.Write($Plan.After, 0, $Plan.After.Length); $stream.Flush() }
    finally { $stream.Dispose() }
    # Replace creates the original-byte backup and installs the new version
    # atomically on supported filesystems. Errors terminate the operation.
    [System.IO.File]::Replace($stage, $Plan.Path, $backup)
    Write-Host "rewrote: $($Plan.Path); backup: $backup"
  } finally {
    if ($created) { [System.IO.File]::Delete($stage) }
  }
}

$repo = Get-RealDirectory (Split-Path -Parent $PSScriptRoot)
foreach ($marker in @("install.sh", "AGENTS.md")) {
  $source = Get-DirectItem (Join-Path $repo $marker)
  if (-not $source -or $source.PSIsContainer) { throw "Run the script from the Agent Kit checkout that created your links." }
}
$localHome = Get-RealDirectory $UserHome
$configDir = Join-Path $localHome ".config/opencode"
$projectPath = if ($Project) { Get-RealDirectory $Project } else { "" }

$files = @(Join-Path $configDir "opencode.json")
if ($projectPath) {
  $files += @(Join-Path $projectPath "opencode.json"; Join-Path $projectPath "opencode.base.json")
}
$fileComparer = if ($onWindows) { [StringComparer]::OrdinalIgnoreCase } else { [StringComparer]::Ordinal }
$configKeys = [System.Collections.Generic.HashSet[string]]::new($fileComparer)
$configs = @(foreach ($file in $files) {
  $path = Get-LocalPath $file
  if ($configKeys.Add($path)) {
    $plan = Plan-Config $path
    if ($null -ne $plan) { $plan }
  }
})

$links = @(
  Find-OwnedLink (Join-Path $configDir "AGENTS.md") (Join-Path $repo "AGENTS.md") $false
  foreach ($name in @("hierarchy-guard", "tailshare")) {
    Find-OwnedLink (Join-Path $configDir "plugins/$name") (Join-Path $repo "plugins/$name") $true
  }
  foreach ($directory in @((Join-Path $configDir "skills"), (Join-Path $localHome ".agents/skills"))) {
    $item = Get-DirectItem $directory
    if (-not $item) { continue }
    if (-not $item.PSIsContainer) { throw "Expected a skills directory: $directory" }
    foreach ($candidate in Get-ChildItem -LiteralPath $directory -Force -ErrorAction Stop) {
      if (Test-Reparse $candidate) {
        Find-OwnedLink $candidate.FullName (Join-Path $repo "skills/$($candidate.Name)") $true
      }
    }
  }
) | Where-Object { $null -ne $_ }

if ($DryRun) {
  foreach ($config in $configs) { Write-Host "would clean legacy agent entries: $($config.Path)" }
  foreach ($link in $links) { Write-Host "would remove link: $($link.Path)" }
} else {
  foreach ($config in $configs) { Write-Config $config }
  foreach ($link in $links) { Remove-OwnedLink $link }
}
if ($configs.Count -eq 0 -and @($links).Count -eq 0) { Write-Host "Nothing to revert." }
