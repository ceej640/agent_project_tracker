<#
.SYNOPSIS
    Find and repair broken root-path references in Project Tracker YAML records.

.DESCRIPTION
    A "broken" path is one whose folder no longer exists on disk. The usual cause
    is a moved ROOT folder (project_root / artifact_root / related_*_roots /
    source_roots) - fixing the root re-resolves every reference beneath it.

    This script resolves each record's root fields, flags the ones that are
    missing, and fuzzy-searches the repository and E:\AgentSpace for a folder with
    the same name. By default it only SUGGESTS fixes (dry run). Use -Apply to
    rewrite the YAML when exactly one confident candidate is found.

    MANUAL FALLBACK: if the folder moved somewhere the search can't find (or you
    simply know the correct path), set it directly:

        Repair-TrackerLinks.ps1 -Id <id> -Field artifact_root -NewPath 'E:\AgentSpace\NewName' -Apply

.EXAMPLE
    .\Repair-TrackerLinks.ps1                       # report all broken roots + suggestions (dry run)

.EXAMPLE
    .\Repair-TrackerLinks.ps1 -Id my-project          # one record

.EXAMPLE
    .\Repair-TrackerLinks.ps1 -Id my-project -Apply   # apply single-candidate fixes

.EXAMPLE
    .\Repair-TrackerLinks.ps1 -Id my-project -Field artifact_root -NewPath 'E:\AgentSpace\<new-folder-name>' -Apply
#>
param(
    [string]$TrackerRoot = "",
    [string]$Id = "",
    [string]$Field = "",
    [string]$NewPath = "",
    [switch]$Apply,
    [switch]$IncludeRefs,
    [int]$SearchDepth = 4
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

if ([string]::IsNullOrWhiteSpace($TrackerRoot)) {
    $TrackerRoot = (Resolve-Path (Join-Path $PSScriptRoot "..")).Path
} else {
    $TrackerRoot = (Resolve-Path $TrackerRoot).Path
}
$RepoRoot = (Resolve-Path (Join-Path $TrackerRoot "..\..")).Path
$ProjectsDir = Join-Path $TrackerRoot "projects"
$InboxDir = Join-Path $TrackerRoot "inbox"
$AgentRoot = "E:\AgentSpace"
$RootFields = @("project_root", "related_project_roots", "source_roots", "artifact_root", "related_artifact_roots")

# ----------------------------------------------------------------------------
# Minimal YAML subset parser (matches Generate-TrackerViews.ps1)
# ----------------------------------------------------------------------------
function Parse-TrackerScalar {
    param([string]$Raw)
    $value = $Raw.Trim()
    if ($value -eq "[]") { return @() }
    if ($value.Length -ge 2) {
        $first = $value.Substring(0, 1); $last = $value.Substring($value.Length - 1, 1)
        if (($first -eq "'" -and $last -eq "'") -or ($first -eq '"' -and $last -eq '"')) {
            $value = $value.Substring(1, $value.Length - 2).Replace("''", "'")
        }
    }
    return $value
}
function ConvertFrom-TrackerYaml {
    param([string]$Path)
    $record = [ordered]@{}
    $currentListKey = $null
    foreach ($line in Get-Content -LiteralPath $Path) {
        if ($line -match '^\s*$' -or $line -match '^\s*#') { continue }
        if ($line -match '^([A-Za-z0-9_]+):\s*(.*)$') {
            $key = $Matches[1]; $raw = $Matches[2]
            if ([string]::IsNullOrWhiteSpace($raw)) {
                $record[$key] = New-Object System.Collections.ArrayList; $currentListKey = $key
            } else {
                $record[$key] = Parse-TrackerScalar $raw; $currentListKey = $null
            }
            continue
        }
        if ($line -match '^\s{2}-\s*(.*)$') {
            if ($null -ne $currentListKey) { [void]$record[$currentListKey].Add((Parse-TrackerScalar $Matches[1])) }
            continue
        }
    }
    foreach ($key in @($record.Keys)) {
        if ($record[$key] -is [System.Collections.ArrayList]) { $record[$key] = @($record[$key]) }
    }
    $record["__file"] = $Path
    return [pscustomobject]$record
}
function Get-FieldList {
    param($Record, [string]$Name)
    if ($Record.PSObject.Properties.Name -contains $Name) {
        $v = $Record.$Name
        if ($null -eq $v) { return @() }
        if ($v -is [array]) { return @($v) }
        return @([string]$v)
    }
    return @()
}
function Expand-Env { param([string]$P) return [Environment]::ExpandEnvironmentVariables($P) }
function Resolve-LocalPath {
    param([string]$Value, [string]$DefaultRoot)
    if ([string]::IsNullOrWhiteSpace($Value) -or $Value -eq "none") { return "" }
    $expanded = Expand-Env $Value
    try {
        if ([System.IO.Path]::IsPathRooted($expanded)) { return [System.IO.Path]::GetFullPath($expanded) }
        return [System.IO.Path]::GetFullPath((Join-Path $DefaultRoot $expanded))
    } catch { return "" }
}
function Get-RelPath {
    param([string]$Base, [string]$Path)
    try { return [System.IO.Path]::GetRelativePath($Base, $Path) }
    catch {
        $b = $Base.TrimEnd("\") + "\"
        if ($Path.StartsWith($b, [System.StringComparison]::OrdinalIgnoreCase)) { return $Path.Substring($b.Length) }
        return $Path
    }
}
function Quote-Yaml { param([string]$V) return "'" + ($V.Replace("'", "''")) + "'" }
function Test-WebUri { param([string]$V) return $V -match '^https?://' }

# ----------------------------------------------------------------------------
# Candidate folder index (leaf name -> full paths)
# ----------------------------------------------------------------------------
function Build-FolderIndex {
    param([string[]]$Roots, [int]$Depth)
    $index = @{}
    foreach ($root in $Roots) {
        if ([string]::IsNullOrWhiteSpace($root) -or -not (Test-Path -LiteralPath $root)) { continue }
        Get-ChildItem -LiteralPath $root -Directory -Recurse -Depth $Depth -ErrorAction SilentlyContinue | ForEach-Object {
            $leaf = $_.Name.ToLowerInvariant()
            if (-not $index.ContainsKey($leaf)) { $index[$leaf] = New-Object System.Collections.Generic.List[string] }
            [void]$index[$leaf].Add($_.FullName)
        }
    }
    return $index
}

# ----------------------------------------------------------------------------
# YAML line rewriters (operate on raw file lines, preserve formatting)
# ----------------------------------------------------------------------------
function Set-ScalarFieldLine {
    param([string[]]$Lines, [string]$FieldName, [string]$NewRawValue)
    $out = @(); $done = $false
    foreach ($line in $Lines) {
        if (-not $done -and $line -match ("^(" + [regex]::Escape($FieldName) + "):\s*(.*)$")) {
            $out += "$($Matches[1]): $NewRawValue"; $done = $true
        } else { $out += $line }
    }
    return [pscustomobject]@{ Lines = $out; Changed = $done }
}
function Set-ListItemLine {
    param([string[]]$Lines, [string]$FieldName, [string]$OldValue, [string]$NewRawValue)
    $out = @(); $inList = $false; $done = $false
    foreach ($line in $Lines) {
        if ($line -match '^([A-Za-z0-9_]+):\s*(.*)$') {
            $inList = ($Matches[1] -eq $FieldName -and [string]::IsNullOrWhiteSpace($Matches[2]))
            $out += $line; continue
        }
        if ($inList -and -not $done -and $line -match '^(\s{2}-\s*)(.*)$') {
            $parsed = Parse-TrackerScalar $Matches[2]
            if ($parsed -eq $OldValue) { $out += "$($Matches[1])$NewRawValue"; $done = $true; continue }
        }
        $out += $line
    }
    return [pscustomobject]@{ Lines = $out; Changed = $done }
}

# ----------------------------------------------------------------------------
# Load records
# ----------------------------------------------------------------------------
if (-not (Test-Path -LiteralPath $ProjectsDir)) { throw "Missing projects directory: $ProjectsDir" }
$files = @()
$files += Get-ChildItem -LiteralPath $ProjectsDir -File -Filter "*.yaml" | Sort-Object Name
if (Test-Path -LiteralPath $InboxDir) { $files += Get-ChildItem -LiteralPath $InboxDir -File -Filter "*.yaml" | Sort-Object Name }
$records = @($files | ForEach-Object { ConvertFrom-TrackerYaml $_.FullName })
if (-not [string]::IsNullOrWhiteSpace($Id)) {
    $records = @($records | Where-Object { (Get-FieldList $_ "id" | Select-Object -First 1) -eq $Id -or $_.id -eq $Id })
    if ($records.Count -eq 0) { throw "No record with id '$Id'." }
}

# ----------------------------------------------------------------------------
# MANUAL OVERRIDE MODE  (-Field + -NewPath)
# ----------------------------------------------------------------------------
if (-not [string]::IsNullOrWhiteSpace($Field) -or -not [string]::IsNullOrWhiteSpace($NewPath)) {
    if ([string]::IsNullOrWhiteSpace($Id)) { throw "Manual override requires -Id." }
    if ([string]::IsNullOrWhiteSpace($Field) -or [string]::IsNullOrWhiteSpace($NewPath)) { throw "Manual override requires both -Field and -NewPath." }
    if ($RootFields -notcontains $Field) { Write-Warning "Field '$Field' is not a standard root field ($($RootFields -join ', '))." }
    $rec = $records[0]
    $file = $rec.__file
    $lines = @(Get-Content -LiteralPath $file)
    $newRaw = Quote-Yaml $NewPath
    $current = Get-FieldList $rec $Field
    $isList = ($rec.PSObject.Properties.Name -contains $Field) -and ($rec.$Field -is [array])
    if ($isList) {
        Write-Host "Field '$Field' is a list. Provide -OldValue semantics by replacing the first missing item is not supported in manual mode; edit the YAML directly:" -ForegroundColor Yellow
        Write-Host "  $file"
        Write-Host "  set one of [$($current -join ', ')] to $NewPath"
        return
    }
    $res = Set-ScalarFieldLine -Lines $lines -FieldName $Field -NewRawValue $newRaw
    if (-not $res.Changed) {
        # field not present yet - append after id line
        Write-Host "Field '$Field' not found in $file; add this line manually:" -ForegroundColor Yellow
        Write-Host "  ${Field}: $newRaw"
        return
    }
    Write-Host "[$Id] $Field : '$($current | Select-Object -First 1)'  ->  '$NewPath'" -ForegroundColor Cyan
    if ($Apply) {
        Set-Content -LiteralPath $file -Value $res.Lines -Encoding UTF8
        Write-Host "  applied to $file" -ForegroundColor Green
        Write-Host "  regenerate views:  & '$PSScriptRoot\Generate-TrackerViews.ps1'"
    } else {
        Write-Host "  (dry run) re-run with -Apply to write the change." -ForegroundColor DarkGray
    }
    return
}

# ----------------------------------------------------------------------------
# SCAN / SUGGEST / APPLY MODE
# ----------------------------------------------------------------------------
Write-Host "Indexing candidate folders under repo + $AgentRoot (depth $SearchDepth)..." -ForegroundColor DarkGray
$index = Build-FolderIndex -Roots @($RepoRoot, $AgentRoot) -Depth $SearchDepth

$totalBroken = 0; $totalApplied = 0; $recordsWithBroken = 0

foreach ($rec in $records) {
    if ($rec.PSObject.Properties.Name -contains "id") { $recId = [string]$rec.id } else { $recId = "(no id)" }
    $brokenRoots = @()
    foreach ($field in $RootFields) {
        foreach ($value in (Get-FieldList $rec $field)) {
            if ([string]::IsNullOrWhiteSpace($value) -or $value -eq "none" -or (Test-WebUri $value)) { continue }
            $full = Resolve-LocalPath -Value $value -DefaultRoot $RepoRoot
            if ([string]::IsNullOrWhiteSpace($full) -or (Test-Path -LiteralPath $full)) { continue }
            $brokenRoots += [pscustomobject]@{ Field = $field; Value = $value; Full = $full }
        }
    }
    if ($brokenRoots.Count -eq 0) { continue }
    $recordsWithBroken++; $totalBroken += $brokenRoots.Count
    Write-Host ""
    Write-Host "=== $recId ===" -ForegroundColor Cyan
    Write-Host "    $($rec.__file)" -ForegroundColor DarkGray

    foreach ($b in $brokenRoots) {
        $leaf = (Split-Path -Leaf $b.Full).ToLowerInvariant()
        $candidates = @()
        if ($index.ContainsKey($leaf)) { $candidates = @($index[$leaf] | Where-Object { $_ -ne $b.Full } | Select-Object -Unique) }
        $isAbsolute = [System.IO.Path]::IsPathRooted((Expand-Env $b.Value))

        Write-Host ("  [{0}] {1}" -f $b.Field, $b.Value) -ForegroundColor Yellow
        Write-Host ("      missing: {0}" -f $b.Full) -ForegroundColor DarkYellow

        if ($candidates.Count -eq 0) {
            Write-Host "      no candidate folder found by name." -ForegroundColor DarkGray
            Write-Host ("      MANUAL FIX: Repair-TrackerLinks.ps1 -Id {0} -Field {1} -NewPath '<correct path>' -Apply" -f $recId, $b.Field)
            continue
        }
        for ($i = 0; $i -lt $candidates.Count; $i++) {
            Write-Host ("      candidate {0}: {1}" -f ($i + 1), $candidates[$i]) -ForegroundColor Green
        }
        if ($candidates.Count -eq 1) {
            $cand = $candidates[0]
            $newValue = if ($isAbsolute) { $cand } else { Get-RelPath -Base $RepoRoot -Path $cand }
            $newRaw = Quote-Yaml $newValue
            $isList = ($rec.PSObject.Properties.Name -contains $b.Field) -and ($rec.($b.Field) -is [array])
            if ($Apply) {
                $lines = @(Get-Content -LiteralPath $rec.__file)
                $res = if ($isList) { Set-ListItemLine -Lines $lines -FieldName $b.Field -OldValue $b.Value -NewRawValue $newRaw } else { Set-ScalarFieldLine -Lines $lines -FieldName $b.Field -NewRawValue $newRaw }
                if ($res.Changed) {
                    Set-Content -LiteralPath $rec.__file -Value $res.Lines -Encoding UTF8
                    $totalApplied++
                    Write-Host ("      APPLIED: {0} -> {1}" -f $b.Value, $newValue) -ForegroundColor Green
                } else {
                    Write-Host "      could not locate the line to edit; fix manually." -ForegroundColor Red
                }
            } else {
                Write-Host ("      SUGGEST: set {0} to '{1}' (re-run with -Apply)" -f $b.Field, $newValue) -ForegroundColor DarkGray
            }
        } else {
            Write-Host "      multiple candidates - choose one and set it manually:" -ForegroundColor DarkGray
            Write-Host ("      Repair-TrackerLinks.ps1 -Id {0} -Field {1} -NewPath '<chosen path>' -Apply" -f $recId, $b.Field)
        }
    }
}

Write-Host ""
Write-Host "------------------------------------------------------------" -ForegroundColor DarkGray
Write-Host ("Records with broken roots: {0}    Broken roots: {1}    Applied: {2}" -f $recordsWithBroken, $totalBroken, $totalApplied)
if ($totalBroken -eq 0) {
    Write-Host "All root paths resolve. Nothing to repair." -ForegroundColor Green
} elseif (-not $Apply) {
    Write-Host "Dry run. Re-run with -Apply to write single-candidate fixes." -ForegroundColor DarkGray
}
if ($totalApplied -gt 0) {
    Write-Host ("Regenerate views:  & '{0}\Generate-TrackerViews.ps1'" -f $PSScriptRoot) -ForegroundColor Cyan
}
