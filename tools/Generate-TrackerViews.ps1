param(
    [string]$TrackerRoot = "",
    [switch]$CheckOnly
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

function Parse-TrackerScalar {
    param([string]$Raw)
    $value = $Raw.Trim()
    if ($value -eq "[]") {
        return @()
    }
    if ($value.Length -ge 2) {
        $first = $value.Substring(0, 1)
        $last = $value.Substring($value.Length - 1, 1)
        if (($first -eq "'" -and $last -eq "'") -or ($first -eq '"' -and $last -eq '"')) {
            $value = $value.Substring(1, $value.Length - 2)
            $value = $value.Replace("''", "'")
        }
    }
    return $value
}

function ConvertFrom-TrackerYaml {
    param([string]$Path)

    $record = [ordered]@{}
    $currentListKey = $null
    $lineNo = 0

    foreach ($line in Get-Content -LiteralPath $Path) {
        $lineNo++
        if ($line -match '^\s*$' -or $line -match '^\s*#') {
            continue
        }

        if ($line -match '^([A-Za-z0-9_]+):\s*(.*)$') {
            $key = $Matches[1]
            $raw = $Matches[2]
            if ([string]::IsNullOrWhiteSpace($raw)) {
                $record[$key] = New-Object System.Collections.ArrayList
                $currentListKey = $key
            } else {
                $record[$key] = Parse-TrackerScalar $raw
                $currentListKey = $null
            }
            continue
        }

        if ($line -match '^\s{2}-\s*(.*)$') {
            if ($null -eq $currentListKey) {
                throw "Unsupported list item without parent key in $Path line $lineNo"
            }
            [void]$record[$currentListKey].Add((Parse-TrackerScalar $Matches[1]))
            continue
        }

        throw "Unsupported YAML syntax in $Path line ${lineNo}: $line"
    }

    foreach ($key in @($record.Keys)) {
        if ($record[$key] -is [System.Collections.ArrayList]) {
            $record[$key] = @($record[$key])
        }
    }

    $relative = Resolve-Path -LiteralPath $Path -Relative
    $record["source_file"] = $relative
    return [pscustomobject]$record
}

function Get-FieldText {
    param($Record, [string]$Field)
    if ($Record.PSObject.Properties.Name -contains $Field) {
        $value = $Record.$Field
        if ($null -eq $value) {
            return ""
        }
        if ($value -is [array]) {
            return ($value -join "; ")
        }
        return [string]$value
    }
    return ""
}

function Get-FieldList {
    param($Record, [string]$Field)
    if ($Record.PSObject.Properties.Name -contains $Field) {
        $value = $Record.$Field
        if ($null -eq $value) {
            return @()
        }
        if ($value -is [array]) {
            return @($value)
        }
        if ($value -is [System.Collections.IEnumerable] -and -not ($value -is [string])) {
            return @($value)
        }
        return @([string]$value)
    }
    return @()
}

function Escape-MarkdownCell {
    param([string]$Value)
    return ($Value.Replace("|", "\|").Replace("`r", " ").Replace("`n", " "))
}

function Test-MatchesAnyPattern {
    param([string]$Value, [string[]]$Patterns)
    $normalizedValue = $Value.Replace("/", "\")
    foreach ($pattern in $Patterns) {
        if ([string]::IsNullOrWhiteSpace($pattern)) {
            continue
        }
        $normalizedPattern = $pattern.Replace("/", "\")
        if ($normalizedValue -like $normalizedPattern) {
            return $true
        }
        if ($normalizedValue -like "*$normalizedPattern*") {
            return $true
        }
        $leaf = Split-Path -Leaf $normalizedValue
        if ($leaf -like $normalizedPattern) {
            return $true
        }
    }
    return $false
}

function Get-RecordSearchText {
    param($Record)
    $fields = @(
        "id", "title", "status", "confidence", "summary", "code_intent",
        "project_root", "related_project_roots", "source_roots", "artifact_root", "related_artifact_roots",
        "tags", "aliases", "confirmed_code_paths", "possible_code_paths",
        "self_registration_paths", "parent_record",
        "artifact_paths", "code_refs", "generated_data_refs", "metadata_refs",
        "figure_source_refs", "figure_raster_refs", "figure_vector_refs",
        "report_refs", "log_refs", "validation_refs", "other_artifact_refs",
        "root_scripts", "entry_points", "manual_run_commands",
        "expected_inputs", "expected_outputs", "dependencies", "session_refs",
        "cleanup_notes", "related_records"
    )
    return (($fields | ForEach-Object { Get-FieldText $Record $_ }) -join " ")
}

function Expand-TrackerEnvironmentPath {
    param([string]$Path)
    return [Environment]::ExpandEnvironmentVariables($Path)
}

function Test-WebUri {
    param([string]$Value)
    return $Value -match '^https?://'
}

function Test-PathPattern {
    param([string]$Value)
    return $Value -match '[\*\?\[]'
}

function ConvertTo-TrackerFileHref {
    param([string]$Path)
    try {
        return ([System.Uri]::new($Path)).AbsoluteUri
    } catch {
        return "file:///" + (($Path -replace '\\', '/') -replace ' ', '%20')
    }
}

function Resolve-TrackerLocalPath {
    param(
        [string]$Value,
        [string]$DefaultRoot
    )
    if ([string]::IsNullOrWhiteSpace($Value) -or $Value -eq "none") {
        return ""
    }
    $expanded = Expand-TrackerEnvironmentPath $Value
    try {
        if ([System.IO.Path]::IsPathRooted($expanded)) {
            return [System.IO.Path]::GetFullPath($expanded)
        }
        return [System.IO.Path]::GetFullPath((Join-Path $DefaultRoot $expanded))
    } catch {
        return ""
    }
}

function Get-TrackerRelativePath {
    param(
        [string]$BasePath,
        [string]$Path
    )
    try {
        return [System.IO.Path]::GetRelativePath($BasePath, $Path)
    } catch {
        $normalizedBase = $BasePath.TrimEnd("\") + "\"
        if ($Path.StartsWith($normalizedBase, [System.StringComparison]::OrdinalIgnoreCase)) {
            return $Path.Substring($normalizedBase.Length)
        }
        return $Path
    }
}

function New-TrackerLinkItem {
    param(
        [string]$Text,
        [string]$Path = "",
        [string]$Href = "",
        [string]$Note = "",
        [string]$Kind = "path",
        [bool]$Exists = $false
    )
    if ([string]::IsNullOrWhiteSpace($Href) -and -not [string]::IsNullOrWhiteSpace($Path)) {
        $Href = ConvertTo-TrackerFileHref $Path
    }
    return [pscustomobject]([ordered]@{
        text = $Text
        href = $Href
        path = $Path
        note = $Note
        kind = $Kind
        exists = $Exists
    })
}

function New-TrackerPathLink {
    param(
        [string]$DisplayText,
        [string]$FullPath,
        [string]$Note = "",
        [string]$Kind = "path"
    )
    if ([string]::IsNullOrWhiteSpace($FullPath)) {
        return $null
    }
    $exists = Test-Path -LiteralPath $FullPath
    return New-TrackerLinkItem -Text $DisplayText -Path $FullPath -Note $Note -Kind $Kind -Exists $exists
}

function Get-TrackerRootEntries {
    param(
        $Record,
        [string]$Field,
        [string]$DefaultRoot
    )
    $entries = @()
    foreach ($value in (Get-FieldList $Record $Field)) {
        if ([string]::IsNullOrWhiteSpace($value) -or $value -eq "none") {
            continue
        }
        if (Test-WebUri $value) {
            $entries += [pscustomobject]([ordered]@{
                value = $value
                full_path = $value
                href = $value
                exists = $true
            })
            continue
        }
        $fullPath = Resolve-TrackerLocalPath -Value $value -DefaultRoot $DefaultRoot
        $entries += [pscustomobject]([ordered]@{
            value = $value
            full_path = $fullPath
            href = ConvertTo-TrackerFileHref $fullPath
            exists = (Test-Path -LiteralPath $fullPath)
        })
    }
    return @($entries)
}

$script:TrackerMatchCache = @{}
$script:MaxDashboardMatchesPerPattern = 30

function Test-TrackerBroadRoot {
    param([string]$RootPath)
    if ([string]::IsNullOrWhiteSpace($RootPath)) {
        return $false
    }
    try {
        $rootFull = [System.IO.Path]::GetFullPath($RootPath).TrimEnd("\")
        $agentFull = [System.IO.Path]::GetFullPath($AgentRoot).TrimEnd("\")
        return [string]::Equals($rootFull, $agentFull, [System.StringComparison]::OrdinalIgnoreCase)
    } catch {
        return $false
    }
}

function Get-TrackerPathMatches {
    param(
        [string]$RootPath,
        [string]$Pattern,
        [string]$ItemKind = "File"
    )
    if ([string]::IsNullOrWhiteSpace($RootPath) -or [string]::IsNullOrWhiteSpace($Pattern)) {
        return @()
    }
    if (-not (Test-Path -LiteralPath $RootPath)) {
        return @()
    }
    $cacheKey = "$RootPath|$Pattern|$ItemKind"
    if ($script:TrackerMatchCache.ContainsKey($cacheKey)) {
        return @($script:TrackerMatchCache[$cacheKey])
    }

    $normalizedPattern = $Pattern.Replace("/", "\")
    $matches = @()
    try {
        if (-not (Test-PathPattern $normalizedPattern)) {
            $fullPath = Resolve-TrackerLocalPath -Value $normalizedPattern -DefaultRoot $RootPath
            if (Test-Path -LiteralPath $fullPath) {
                $matches = @(Get-Item -LiteralPath $fullPath -ErrorAction SilentlyContinue)
            }
        } else {
            $recursive = $normalizedPattern -like "*\**\*" -or $normalizedPattern.StartsWith("**\")
            $leaf = Split-Path -Leaf $normalizedPattern
            if ([string]::IsNullOrWhiteSpace($leaf) -or $leaf -eq "**") {
                $leaf = "*"
            }
            $filter = if (Test-PathPattern $leaf) { $leaf } else { "*" }
            $patternForLike = $normalizedPattern.Replace("**", "*")

            if (-not $recursive) {
                $pathPattern = Join-Path $RootPath $normalizedPattern
                $items = if ($ItemKind -eq "Directory") {
                    Get-ChildItem -Path $pathPattern -Directory -ErrorAction SilentlyContinue
                } elseif ($ItemKind -eq "Any") {
                    Get-ChildItem -Path $pathPattern -ErrorAction SilentlyContinue
                } else {
                    Get-ChildItem -Path $pathPattern -File -ErrorAction SilentlyContinue
                }
                $matches = @($items | Select-Object -First $script:MaxDashboardMatchesPerPattern)
            } else {
                $segments = @($normalizedPattern -split '\\')
                $baseCandidates = @()
                if ($segments.Count -gt 0 -and $segments[0] -ne "**" -and (Test-PathPattern $segments[0])) {
                    $baseCandidates = @(Get-ChildItem -LiteralPath $RootPath -Directory -Filter $segments[0] -ErrorAction SilentlyContinue)
                } else {
                    $prefix = New-Object System.Collections.Generic.List[string]
                    foreach ($segment in $segments) {
                        if ($segment -eq "**" -or (Test-PathPattern $segment)) {
                            break
                        }
                        $prefix.Add($segment)
                    }
                    $basePath = $RootPath
                    if ($prefix.Count -gt 0) {
                        $basePath = Join-Path $RootPath (($prefix.ToArray()) -join "\")
                    }
                    if (Test-Path -LiteralPath $basePath) {
                        $baseCandidates = @(Get-Item -LiteralPath $basePath -ErrorAction SilentlyContinue)
                    }
                }
                $found = @()
                foreach ($base in $baseCandidates) {
                    $remaining = $script:MaxDashboardMatchesPerPattern - $found.Count
                    if ($remaining -le 0) {
                        break
                    }
                    $candidateMatches = if ($ItemKind -eq "Directory") {
                        Get-ChildItem -LiteralPath $base.FullName -Directory -Recurse -Filter $filter -ErrorAction SilentlyContinue | Where-Object {
                            $relative = (Get-TrackerRelativePath -BasePath $RootPath -Path $_.FullName).Replace("/", "\")
                            $relative -like $patternForLike
                        } | Select-Object -First $remaining
                    } elseif ($ItemKind -eq "Any") {
                        Get-ChildItem -LiteralPath $base.FullName -Recurse -Filter $filter -ErrorAction SilentlyContinue | Where-Object {
                            $relative = (Get-TrackerRelativePath -BasePath $RootPath -Path $_.FullName).Replace("/", "\")
                            $relative -like $patternForLike
                        } | Select-Object -First $remaining
                    } else {
                        Get-ChildItem -LiteralPath $base.FullName -File -Recurse -Filter $filter -ErrorAction SilentlyContinue | Where-Object {
                            $relative = (Get-TrackerRelativePath -BasePath $RootPath -Path $_.FullName).Replace("/", "\")
                            $relative -like $patternForLike
                        } | Select-Object -First $remaining
                    }
                    foreach ($item in @($candidateMatches)) {
                        $relative = (Get-TrackerRelativePath -BasePath $RootPath -Path $item.FullName).Replace("/", "\")
                        $found += $item
                    }
                    if ($found.Count -ge $script:MaxDashboardMatchesPerPattern) {
                        break
                    }
                }
                $matches = @($found)
            }
        }
    } catch {
        $matches = @()
    }
    $script:TrackerMatchCache[$cacheKey] = @($matches)
    return @($matches)
}

function Get-TrackerPatternBasePath {
    param(
        [string]$RootPath,
        [string]$Pattern
    )
    if ([string]::IsNullOrWhiteSpace($RootPath)) {
        return ""
    }
    if ([string]::IsNullOrWhiteSpace($Pattern)) {
        return $RootPath
    }
    $normalizedPattern = $Pattern.Replace("/", "\")
    if (-not (Test-PathPattern $normalizedPattern)) {
        $fullPath = Resolve-TrackerLocalPath -Value $normalizedPattern -DefaultRoot $RootPath
        if ([string]::IsNullOrWhiteSpace($fullPath)) {
            return $RootPath
        }
        if (Test-Path -LiteralPath $fullPath -PathType Container) {
            return $fullPath
        }
        $parent = Split-Path -Parent $fullPath
        if ([string]::IsNullOrWhiteSpace($parent)) {
            return $RootPath
        }
        return $parent
    }

    $segments = @($normalizedPattern -split '\\')
    $prefix = New-Object System.Collections.Generic.List[string]
    foreach ($segment in $segments) {
        if ($segment -eq "**" -or (Test-PathPattern $segment)) {
            break
        }
        $prefix.Add($segment)
    }
    if ($prefix.Count -eq 0) {
        return $RootPath
    }
    return [System.IO.Path]::GetFullPath((Join-Path $RootPath (($prefix.ToArray()) -join "\")))
}

function Add-TrackerFolderGroup {
    param(
        $Groups,
        [string]$RootPath,
        [string]$FolderPath,
        [string]$Ref,
        [int]$MatchCount = 0,
        [bool]$MaybeMore = $false,
        [string]$ExtraNote = ""
    )
    if ([string]::IsNullOrWhiteSpace($FolderPath)) {
        return
    }
    $key = $FolderPath.ToLowerInvariant()
    if (-not $Groups.Contains($key)) {
        $relative = Get-TrackerRelativePath -BasePath $RootPath -Path $FolderPath
        if ([string]::IsNullOrWhiteSpace($relative)) {
            $relative = "."
        }
        $Groups[$key] = [ordered]@{
            Text = $relative
            Path = $FolderPath
            Notes = @()
        }
    }

    if (-not [string]::IsNullOrWhiteSpace($ExtraNote)) {
        $Groups[$key].Notes += $ExtraNote
        return
    }

    if ($MatchCount -gt 0) {
        $countText = if ($MaybeMore) { "at least $MatchCount matches" } elseif ($MatchCount -eq 1) { "1 match" } else { "$MatchCount matches" }
        $Groups[$key].Notes += "${Ref}: $countText"
    } else {
        $Groups[$key].Notes += "${Ref}: no matches found"
    }
}

function Add-TrackerResolvedRefLinks {
    param(
        $Links,
        [string]$Field,
        [string[]]$Refs,
        [object[]]$RootEntries,
        [string]$FallbackRoot,
        [string]$ItemKind = "File",
        [bool]$ExpandWildcards = $true,
        [bool]$GroupMatchesByParent = $false
    )
    $items = @()
    $seen = @{}
    $folderGroups = [ordered]@{}
    foreach ($ref in $Refs) {
        if ([string]::IsNullOrWhiteSpace($ref)) {
            continue
        }
        if ($ref -match '[<>|]') {
            $items += (New-TrackerLinkItem -Text $ref -Note "Placeholder or non-resolvable pattern" -Kind "text" -Exists $false)
            continue
        }
        if (Test-WebUri $ref) {
            $items += (New-TrackerLinkItem -Text $ref -Href $ref -Kind "web" -Exists $true)
            continue
        }
        $targetRoots = @($RootEntries)
        if ($targetRoots.Count -eq 0 -and -not [string]::IsNullOrWhiteSpace($FallbackRoot)) {
            $targetRoots = @([pscustomobject]([ordered]@{
                value = $FallbackRoot
                full_path = $FallbackRoot
                href = ConvertTo-TrackerFileHref $FallbackRoot
                exists = (Test-Path -LiteralPath $FallbackRoot)
            }))
        }
        foreach ($root in $targetRoots) {
            if ([string]::IsNullOrWhiteSpace($root.full_path) -or (Test-WebUri $root.full_path)) {
                continue
            }
            if (Test-PathPattern $ref) {
                $baseFolder = Get-TrackerPatternBasePath -RootPath $root.full_path -Pattern $ref
                if (-not $ExpandWildcards) {
                    $rootLabel = if ([string]::IsNullOrWhiteSpace($root.value)) { $root.full_path } else { $root.value }
                    if ($GroupMatchesByParent) {
                        Add-TrackerFolderGroup -Groups $folderGroups -RootPath $root.full_path -FolderPath $baseFolder -Ref $ref -ExtraNote "${ref}: wildcard pattern, open $rootLabel and use this pattern"
                        continue
                    }
                    $items += (New-TrackerPathLink -DisplayText $ref -FullPath $root.full_path -Note "Wildcard pattern; open $rootLabel and use this pattern" -Kind "pattern")
                    continue
                }
                if ($Field -eq "log_refs") {
                    $rootLabel = if ([string]::IsNullOrWhiteSpace($root.value)) { $root.full_path } else { $root.value }
                    if ($GroupMatchesByParent) {
                        Add-TrackerFolderGroup -Groups $folderGroups -RootPath $root.full_path -FolderPath $baseFolder -Ref $ref -ExtraNote "${ref}: log wildcard not expanded automatically under $rootLabel"
                        continue
                    }
                    $items += (New-TrackerPathLink -DisplayText $ref -FullPath $root.full_path -Note "Log wildcard not expanded automatically under $rootLabel" -Kind "pattern")
                    continue
                }
                if ((Test-TrackerBroadRoot $root.full_path) -and ($ref -like "*\**\*" -or $ref.StartsWith("**\"))) {
                    $rootLabel = if ([string]::IsNullOrWhiteSpace($root.value)) { $root.full_path } else { $root.value }
                    if ($GroupMatchesByParent) {
                        Add-TrackerFolderGroup -Groups $folderGroups -RootPath $root.full_path -FolderPath $baseFolder -Ref $ref -ExtraNote "${ref}: broad recursive pattern under $rootLabel"
                        continue
                    }
                    $items += (New-TrackerPathLink -DisplayText $ref -FullPath $root.full_path -Note "Broad recursive pattern under $rootLabel; open root and use this pattern" -Kind "pattern")
                    continue
                }
                $matches = @(Get-TrackerPathMatches -RootPath $root.full_path -Pattern $ref -ItemKind $ItemKind)
                if ($matches.Count -eq 0) {
                    $rootLabel = if ([string]::IsNullOrWhiteSpace($root.value)) { $root.full_path } else { $root.value }
                    if ($GroupMatchesByParent) {
                        Add-TrackerFolderGroup -Groups $folderGroups -RootPath $root.full_path -FolderPath $baseFolder -Ref $ref -MatchCount 0
                        continue
                    }
                    $items += (New-TrackerPathLink -DisplayText $ref -FullPath $root.full_path -Note "No matches under $rootLabel" -Kind "pattern")
                    continue
                }
                if ($GroupMatchesByParent) {
                    Add-TrackerFolderGroup -Groups $folderGroups -RootPath $root.full_path -FolderPath $baseFolder -Ref $ref -MatchCount $matches.Count -MaybeMore ($matches.Count -ge $script:MaxDashboardMatchesPerPattern)
                    continue
                }
                foreach ($match in $matches) {
                    $key = $match.FullName.ToLowerInvariant()
                    if ($seen.ContainsKey($key)) {
                        continue
                    }
                    $seen[$key] = $true
                    $relative = Get-TrackerRelativePath -BasePath $root.full_path -Path $match.FullName
                    $items += (New-TrackerPathLink -DisplayText $relative -FullPath $match.FullName -Note "Matched $ref" -Kind "match")
                }
                if ($matches.Count -ge $script:MaxDashboardMatchesPerPattern) {
                    $rootLabel = if ([string]::IsNullOrWhiteSpace($root.value)) { $root.full_path } else { $root.value }
                    $items += (New-TrackerPathLink -DisplayText "More matches may exist for $ref" -FullPath $root.full_path -Note "Showing first $script:MaxDashboardMatchesPerPattern matches under $rootLabel" -Kind "pattern")
                }
            } else {
                $fullPath = Resolve-TrackerLocalPath -Value $ref -DefaultRoot $root.full_path
                if ([string]::IsNullOrWhiteSpace($fullPath)) {
                    $items += (New-TrackerLinkItem -Text $ref -Note "Could not resolve path" -Kind "text" -Exists $false)
                    continue
                }
                if ($GroupMatchesByParent) {
                    $folderPath = if (Test-Path -LiteralPath $fullPath -PathType Container) { $fullPath } else { Split-Path -Parent $fullPath }
                    $leaf = Split-Path -Leaf $fullPath
                    Add-TrackerFolderGroup -Groups $folderGroups -RootPath $root.full_path -FolderPath $folderPath -Ref $ref -ExtraNote "Contains $leaf"
                    continue
                }
                $key = $fullPath.ToLowerInvariant()
                if ($seen.ContainsKey($key)) {
                    continue
                }
                $seen[$key] = $true
                $items += (New-TrackerPathLink -DisplayText $ref -FullPath $fullPath -Kind "path")
            }
        }
    }
    foreach ($groupKey in $folderGroups.Keys) {
        $group = $folderGroups[$groupKey]
        $notes = @($group.Notes | Where-Object { -not [string]::IsNullOrWhiteSpace($_) } | Select-Object -Unique)
        $items += (New-TrackerPathLink -DisplayText $group.Text -FullPath $group.Path -Note ($notes -join "; ") -Kind "folder")
    }
    if ($items.Count -gt 0) {
        $Links[$Field] = @($items)
    }
}

function Get-SessionJsonlIndex {
    $byId = @{}
    $sessionsRoot = Join-Path $env:USERPROFILE ".codex\sessions"
    if (Test-Path -LiteralPath $sessionsRoot) {
        Get-ChildItem -LiteralPath $sessionsRoot -Recurse -File -Filter "*.jsonl" -ErrorAction SilentlyContinue | ForEach-Object {
            if ($_.Name -match '([0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12})') {
                $sid = $Matches[1]
                if (-not $byId.ContainsKey($sid)) {
                    $byId[$sid] = $_.FullName
                }
            }
        }
    }
    return $byId
}

function Add-TrackerSessionLinks {
    param(
        $Links,
        [string[]]$SessionRefs,
        [hashtable]$SessionJsonlById
    )
    $items = @()
    foreach ($sessionRef in $SessionRefs) {
        if ([string]::IsNullOrWhiteSpace($sessionRef)) {
            continue
        }
        $sessionId = ""
        if ($sessionRef -match '([0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12})') {
            $sessionId = $Matches[1]
        }
        if (-not [string]::IsNullOrWhiteSpace($sessionId) -and $SessionJsonlById.ContainsKey($sessionId)) {
            $items += (New-TrackerPathLink -DisplayText $sessionRef -FullPath $SessionJsonlById[$sessionId] -Note "Session JSONL" -Kind "session")
        } else {
            $items += (New-TrackerLinkItem -Text $sessionRef -Kind "text" -Exists $false)
        }
    }
    if ($items.Count -gt 0) {
        $Links["session_refs"] = @($items)
    }
}

function Add-TrackerArtifactFolderSummary {
    param(
        $Links,
        [string[]]$Fields
    )
    $labels = @{
        generated_data_refs = "generated data"
        metadata_refs = "metadata"
        figure_source_refs = "figure source"
        figure_raster_refs = "figure raster"
        figure_vector_refs = "figure vector"
        log_refs = "logs"
        validation_refs = "validation"
        other_artifact_refs = "other artifacts"
    }
    $groups = [ordered]@{}
    foreach ($field in $Fields) {
        if (-not $Links.Contains($field)) {
            continue
        }
        $label = if ($labels.ContainsKey($field)) { $labels[$field] } else { $field }
        foreach ($item in @($Links[$field])) {
            if ($item.kind -ne "folder" -and $item.kind -ne "pattern") {
                continue
            }
            $path = [string]$item.path
            if ([string]::IsNullOrWhiteSpace($path)) {
                continue
            }
            $key = $path.ToLowerInvariant()
            if (-not $groups.Contains($key)) {
                $groups[$key] = [ordered]@{
                    Text = [string]$item.text
                    Path = $path
                    Notes = @()
                }
            }
            $note = [string]$item.note
            if ([string]::IsNullOrWhiteSpace($note)) {
                $note = [string]$item.text
            }
            $groups[$key].Notes += "${label}: $note"
        }
    }

    $items = @()
    foreach ($key in $groups.Keys) {
        $group = $groups[$key]
        $notes = @($group.Notes | Where-Object { -not [string]::IsNullOrWhiteSpace($_) } | Select-Object -Unique)
        $items += (New-TrackerPathLink -DisplayText $group.Text -FullPath $group.Path -Note ($notes -join "; ") -Kind "folder")
    }
    if ($items.Count -gt 0) {
        $Links["artifact_folder_summary"] = @($items)
    }
}

function Add-TrackerDashboardMetadata {
    param([object[]]$Records)
    $sessionJsonlById = Get-SessionJsonlIndex
    foreach ($record in $Records) {
        $links = [ordered]@{}
        $projectRoots = @()
        $projectRoots += @(Get-TrackerRootEntries -Record $record -Field "project_root" -DefaultRoot $RepoRoot)
        $projectRoots += @(Get-TrackerRootEntries -Record $record -Field "related_project_roots" -DefaultRoot $RepoRoot)
        $sourceRoots = @(Get-TrackerRootEntries -Record $record -Field "source_roots" -DefaultRoot $RepoRoot)
        $artifactRoots = @()
        $artifactRoots += @(Get-TrackerRootEntries -Record $record -Field "artifact_root" -DefaultRoot $RepoRoot)
        $artifactRoots += @(Get-TrackerRootEntries -Record $record -Field "related_artifact_roots" -DefaultRoot $RepoRoot)
        $expandArtifactMatches = (Get-FieldText $record "expand_artifact_refs") -eq "true"

        foreach ($rootField in @("project_root", "related_project_roots", "source_roots", "artifact_root", "related_artifact_roots")) {
            $rootDefault = $RepoRoot
            $rootLinks = @()
            foreach ($root in (Get-TrackerRootEntries -Record $record -Field $rootField -DefaultRoot $rootDefault)) {
                if (Test-WebUri $root.full_path) {
                    $rootLinks += (New-TrackerLinkItem -Text $root.value -Href $root.href -Kind "web" -Exists $true)
                } else {
                    $note = if ($root.value -ne $root.full_path) { "from $($root.value)" } else { "" }
                    $rootLinks += (New-TrackerPathLink -DisplayText $root.full_path -FullPath $root.full_path -Note $note -Kind "root")
                }
            }
            if ($rootLinks.Count -gt 0) {
                $links[$rootField] = @($rootLinks)
            }
        }

        Add-TrackerResolvedRefLinks -Links $links -Field "source_file" -Refs @((Get-FieldText $record "source_file")) -RootEntries @() -FallbackRoot $RepoRoot -ItemKind "File"
        Add-TrackerResolvedRefLinks -Links $links -Field "self_registration_paths" -Refs @(Get-FieldList $record "self_registration_paths") -RootEntries @() -FallbackRoot $RepoRoot -ItemKind "File"
        Add-TrackerResolvedRefLinks -Links $links -Field "confirmed_code_paths" -Refs @(Get-FieldList $record "confirmed_code_paths") -RootEntries @() -FallbackRoot $RepoRoot -ItemKind "Any"
        Add-TrackerResolvedRefLinks -Links $links -Field "possible_code_paths" -Refs @(Get-FieldList $record "possible_code_paths") -RootEntries $projectRoots -FallbackRoot $RepoRoot -ItemKind "Any"
        Add-TrackerResolvedRefLinks -Links $links -Field "root_scripts" -Refs @(Get-FieldList $record "root_scripts") -RootEntries @() -FallbackRoot $RepoRoot -ItemKind "File"
        Add-TrackerResolvedRefLinks -Links $links -Field "code_refs" -Refs @(Get-FieldList $record "code_refs") -RootEntries $projectRoots -FallbackRoot $RepoRoot -ItemKind "File"
        Add-TrackerResolvedRefLinks -Links $links -Field "artifact_paths" -Refs @(Get-FieldList $record "artifact_paths") -RootEntries $artifactRoots -FallbackRoot $RepoRoot -ItemKind "Any"
        $artifactSummaryFields = @("generated_data_refs", "metadata_refs", "figure_source_refs", "figure_raster_refs", "figure_vector_refs", "log_refs", "validation_refs", "other_artifact_refs")
        foreach ($artifactField in @("generated_data_refs", "metadata_refs", "figure_source_refs", "figure_raster_refs", "figure_vector_refs", "report_refs", "log_refs", "validation_refs", "other_artifact_refs")) {
            $groupArtifactFolders = $artifactField -ne "report_refs"
            Add-TrackerResolvedRefLinks -Links $links -Field $artifactField -Refs @(Get-FieldList $record $artifactField) -RootEntries $artifactRoots -FallbackRoot "" -ItemKind "File" -ExpandWildcards $expandArtifactMatches -GroupMatchesByParent $groupArtifactFolders
        }
        Add-TrackerArtifactFolderSummary -Links $links -Fields $artifactSummaryFields
        Add-TrackerSessionLinks -Links $links -SessionRefs @(Get-FieldList $record "session_refs") -SessionJsonlById $sessionJsonlById

        $linkSearch = @()
        foreach ($field in $links.Keys) {
            foreach ($item in @($links[$field])) {
                $linkSearch += [string]$item.text
                $linkSearch += [string]$item.path
                $linkSearch += [string]$item.note
            }
        }
        $record | Add-Member -NotePropertyName "_links" -NotePropertyValue ([pscustomobject]$links) -Force
        $record | Add-Member -NotePropertyName "_link_search" -NotePropertyValue (($linkSearch | Where-Object { -not [string]::IsNullOrWhiteSpace($_) }) -join " ") -Force
    }
}

if (-not (Test-Path -LiteralPath $ProjectsDir)) {
    throw "Missing projects directory: $ProjectsDir"
}

$recordFiles = @()
$recordFiles += Get-ChildItem -LiteralPath $ProjectsDir -File -Filter "*.yaml" | Sort-Object Name
if (Test-Path -LiteralPath $InboxDir) {
    $recordFiles += Get-ChildItem -LiteralPath $InboxDir -File -Filter "*.yaml" | Sort-Object Name
}

if ($recordFiles.Count -eq 0) {
    throw "No tracker YAML records found."
}

$records = @($recordFiles | ForEach-Object { ConvertFrom-TrackerYaml $_.FullName })

$required = @("id", "title", "status", "confidence", "updated", "summary")
foreach ($record in $records) {
    foreach ($field in $required) {
        if ([string]::IsNullOrWhiteSpace((Get-FieldText $record $field))) {
            throw "Record $($record.source_file) is missing required field '$field'."
        }
    }
}

$dupes = $records | Group-Object id | Where-Object { $_.Count -gt 1 }
if ($dupes) {
    throw "Duplicate tracker ids: $((@($dupes) | ForEach-Object { $_.Name }) -join ', ')"
}

$records = @($records | Sort-Object status, title)

$generatedAt = (Get-Date).ToString("yyyy-MM-dd HH:mm:ss zzz")

$allCodePatterns = @()
foreach ($record in $records) {
    $allCodePatterns += @(Get-FieldList $record "confirmed_code_paths")
    $allCodePatterns += @(Get-FieldList $record "possible_code_paths")
}
$allCodePatterns = @($allCodePatterns | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
$allArtifactPatterns = @($records | ForEach-Object { Get-FieldList $_ "artifact_paths" }) | Where-Object { -not [string]::IsNullOrWhiteSpace($_) }
$allArtifactPatterns += @($records | ForEach-Object { Get-FieldText $_ "artifact_root" }) | Where-Object { -not [string]::IsNullOrWhiteSpace($_) -and $_ -ne "none" }
$allArtifactPatterns += @($records | ForEach-Object { Get-FieldList $_ "related_artifact_roots" }) | Where-Object { -not [string]::IsNullOrWhiteSpace($_) -and $_ -ne "none" }
$allArtifactPatterns = @($allArtifactPatterns | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
$allRootScriptPatterns = @($records | ForEach-Object { Get-FieldList $_ "root_scripts" }) | Where-Object { -not [string]::IsNullOrWhiteSpace($_) }
$allSessionRefs = @($records | ForEach-Object { Get-FieldList $_ "session_refs" }) | Where-Object { -not [string]::IsNullOrWhiteSpace($_) }

$ignoredTopDirs = @(".claude", ".vscode", "docs", "DataForTest", "OrigControlSoftware", "PhaseDiversity")
$repoDirs = Get-ChildItem -LiteralPath $RepoRoot -Directory | Where-Object { $ignoredTopDirs -notcontains $_.Name }
$untrackedRepoDirs = @($repoDirs | Where-Object { -not (Test-MatchesAnyPattern $_.Name $allCodePatterns) -and -not (Test-MatchesAnyPattern $_.FullName $allCodePatterns) } | Select-Object -ExpandProperty Name)

$rootCodeFiles = Get-ChildItem -LiteralPath $RepoRoot -File | Where-Object { $_.Extension -in ".m", ".mlx", ".py", ".ps1" }
$untrackedRootScripts = @($rootCodeFiles | Where-Object { -not (Test-MatchesAnyPattern $_.Name $allRootScriptPatterns) } | Select-Object -ExpandProperty Name)

$untrackedAgentDirs = @()
if (Test-Path -LiteralPath $AgentRoot) {
    $untrackedAgentDirs = @(Get-ChildItem -LiteralPath $AgentRoot -Directory | Where-Object {
        $_.Name -ne ".claude" -and
        -not (Test-MatchesAnyPattern $_.FullName $allArtifactPatterns) -and
        -not (Test-MatchesAnyPattern $_.Name $allArtifactPatterns)
    } | Select-Object -ExpandProperty Name)
}

$untrackedSessions = @()
$sessionIndex = Join-Path $env:USERPROFILE ".codex\session_index.jsonl"
if (Test-Path -LiteralPath $sessionIndex) {
    $sessions = Get-Content -LiteralPath $sessionIndex | Where-Object { -not [string]::IsNullOrWhiteSpace($_) } | ForEach-Object { $_ | ConvertFrom-Json }
    $untrackedSessions = @($sessions | Where-Object {
        $sid = [string]$_.id
        $thread = [string]$_.thread_name
        -not (($allSessionRefs -join " ") -like "*$sid*" -or ($allSessionRefs -join " ") -like "*$thread*")
    } | ForEach-Object { "$($_.updated_at) | $($_.id) | $($_.thread_name)" })
}

$selfRegistrationIssues = @()
foreach ($record in $records) {
    foreach ($registrationPath in (Get-FieldList $record "self_registration_paths")) {
        if ([string]::IsNullOrWhiteSpace($registrationPath)) {
            continue
        }
        if ([System.IO.Path]::IsPathRooted($registrationPath)) {
            $fullRegistrationPath = $registrationPath
        } else {
            $fullRegistrationPath = Join-Path $RepoRoot $registrationPath
        }
        if (-not (Test-Path -LiteralPath $fullRegistrationPath -PathType Leaf)) {
            $selfRegistrationIssues += "$($record.id): missing self-registration manifest $registrationPath"
            continue
        }
        try {
            $manifest = ConvertFrom-TrackerYaml $fullRegistrationPath
            $manifestTrackerId = Get-FieldText $manifest "tracker_id"
            if ($manifestTrackerId -ne (Get-FieldText $record "id")) {
                $selfRegistrationIssues += "$($record.id): manifest $registrationPath has tracker_id '$manifestTrackerId'"
            }
            $scope = Get-FieldText $manifest "registration_scope"
            if ([string]::IsNullOrWhiteSpace($scope)) {
                $selfRegistrationIssues += "$($record.id): manifest $registrationPath is missing registration_scope"
            }
            $manifestProjectRoot = Get-FieldText $manifest "project_root"
            if ([string]::IsNullOrWhiteSpace($manifestProjectRoot)) {
                $selfRegistrationIssues += "$($record.id): manifest $registrationPath is missing project_root"
            }
            $manifestArtifactRoot = Get-FieldText $manifest "artifact_root"
            if ([string]::IsNullOrWhiteSpace($manifestArtifactRoot)) {
                $selfRegistrationIssues += "$($record.id): manifest $registrationPath is missing artifact_root"
            }
        } catch {
            $selfRegistrationIssues += "$($record.id): failed to parse manifest $registrationPath ($($_.Exception.Message))"
        }
    }
}

$relativeReferenceIssues = @()
$absolutePathRootFields = @("project_root", "related_project_roots", "source_roots", "artifact_root", "related_artifact_roots", "source_file")
$relativeReferenceFields = @(
    "code_refs", "generated_data_refs", "metadata_refs", "figure_source_refs",
    "figure_raster_refs", "figure_vector_refs", "report_refs", "log_refs",
    "validation_refs", "other_artifact_refs"
)
foreach ($record in $records) {
    foreach ($field in $relativeReferenceFields) {
        foreach ($ref in (Get-FieldList $record $field)) {
            if ([string]::IsNullOrWhiteSpace($ref)) {
                continue
            }
            if ($ref -match '^[A-Za-z]:\\' -or $ref -match '^\\\\') {
                $relativeReferenceIssues += "$($record.id): $field should be relative but is '$ref'"
            }
        }
    }
    foreach ($property in $record.PSObject.Properties) {
        $field = $property.Name
        if ($field.StartsWith("_")) {
            continue
        }
        if ($absolutePathRootFields -contains $field) {
            continue
        }
        foreach ($value in (Get-FieldList $record $field)) {
            if ([string]::IsNullOrWhiteSpace($value)) {
                continue
            }
            if ($value -match '[A-Za-z]:\\' -or $value -match '\\\\' -or $value -match '%USERPROFILE%\\') {
                $relativeReferenceIssues += "$($record.id): $field should not contain absolute path text '$value'"
            }
        }
    }
}

if (-not $CheckOnly) {
    Add-TrackerDashboardMetadata -Records $records
    $json = $records | ConvertTo-Json -Depth 8
    $trackerRelPath = Get-TrackerRelativePath -BasePath $RepoRoot -Path $TrackerRoot
    $meta = [ordered]@{
        generatedAt = $generatedAt
        repoRoot    = $RepoRoot
        trackerRel  = $trackerRelPath
        counts = [ordered]@{
            records              = $records.Count
            untrackedRepoDirs    = $untrackedRepoDirs.Count
            untrackedRootScripts = $untrackedRootScripts.Count
            untrackedAgentDirs   = $untrackedAgentDirs.Count
            unlinkedSessions     = $untrackedSessions.Count
            selfRegIssues        = $selfRegistrationIssues.Count
            relativeRefIssues    = $relativeReferenceIssues.Count
        }
        issues = [ordered]@{
            untrackedRepoDirs    = @($untrackedRepoDirs)
            untrackedRootScripts = @($untrackedRootScripts)
            untrackedAgentDirs   = @($untrackedAgentDirs)
            unlinkedSessions     = @($untrackedSessions)
            selfRegIssues        = @($selfRegistrationIssues)
            relativeRefIssues    = @($relativeReferenceIssues)
        }
    }
    $metaJson = $meta | ConvertTo-Json -Depth 6
    $htmlTemplate = @'
<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta name="color-scheme" content="light dark">
<meta name="darkreader-lock">
<title>Project Tracker</title>
<script>
/* set theme before paint to avoid flash; default = system */
(function(){try{var s=localStorage.getItem("pt-theme");var t=(s==="light"||s==="dark")?s:((window.matchMedia&&matchMedia("(prefers-color-scheme:dark)").matches)?"dark":"light");document.documentElement.setAttribute("data-theme",t);}catch(e){}})();
</script>
<style>
:root{
  /* brand constants (theme-independent) */
  --teal:#058D96; --sgreen:#00A450; --mgreen:#52B448; --lgreen:#8AC341;
  --gradient:linear-gradient(90deg,var(--teal) 0%,var(--sgreen) 35%,var(--mgreen) 68%,var(--lgreen) 100%);
  --font-sans:"Helvetica Neue","HelveticaNeue",Helvetica,Arial,system-ui,"Segoe UI",Roboto,sans-serif;
  --font-mono:"SF Mono","Menlo","Consolas","Roboto Mono",ui-monospace,monospace;
  --tracking-eyebrow:0.12em;
  --ease:cubic-bezier(0.2,0,0,1);

  /* ===== LIGHT THEME (default) ===== */
  --bg-app:#F4F6F6; --bg-panel:#FFFFFF; --bg-elev:#FFFFFF; --bg-subtle:#F2F2F2; --bg-hover:#F7F8F8;
  --border:#E5E5E5; --border-2:#C9CFCF; --border-strong:#1A1A1A;
  --fg:#1A1A1A; --fg-2:#555555; --fg-3:#808080;
  --accent:#058D96; --accent-hover:#046B72; --accent-soft:#E6F4F5; --accent-soft-bd:#B9DFE2;
  --alert:#BC3B2C; --alert-bg:#FBECEA; --alert-bd:#EEC4BD;
  --cmd-bg:#1A1A1A; --cmd-fg:#E8F3F0; --cmd-btn:rgba(255,255,255,0.08); --cmd-btn-bd:rgba(255,255,255,0.18); --cmd-btn-fg:#9fb8b4;
  --ring:rgba(5,141,150,0.20);
  /* status accent colors */
  --c-active:#058D96; --c-stable:#00A450; --c-cleanup:#B26B00; --c-pending:#6E6A86; --c-legacy:#808080; --c-archived:#9AA0A0;
  color-scheme:light;
}
:root[data-theme="dark"]{
  --bg-app:#0F1416; --bg-panel:#171F22; --bg-elev:#1C262A; --bg-subtle:#202B2F; --bg-hover:#1E2A2E;
  --border:#2A363B; --border-2:#3A484E; --border-strong:#E7ECEC;
  --fg:#E7ECEC; --fg-2:#A6B0B2; --fg-3:#717D80;
  --accent:#2FBCC8; --accent-hover:#5BD0D9; --accent-soft:rgba(47,188,200,0.15); --accent-soft-bd:rgba(47,188,200,0.34);
  --alert:#F08A7B; --alert-bg:rgba(240,138,123,0.13); --alert-bd:rgba(240,138,123,0.32);
  --cmd-bg:#0A0E0F; --cmd-fg:#CFE6E2; --cmd-btn:rgba(255,255,255,0.07); --cmd-btn-bd:rgba(255,255,255,0.16); --cmd-btn-fg:#8aa6a2;
  --ring:rgba(47,188,200,0.30);
  --c-active:#2FBCC8; --c-stable:#3FCB78; --c-cleanup:#E2A53F; --c-pending:#ADA9C6; --c-legacy:#97A1A3; --c-archived:#7B8589;
  color-scheme:dark;
}

*{box-sizing:border-box;}
html,body{height:100%;}
body{
  margin:0; font-family:var(--font-sans); color:var(--fg); background:var(--bg-app);
  font-size:15px; line-height:1.45; -webkit-font-smoothing:antialiased; -moz-osx-font-smoothing:grayscale;
  display:flex; flex-direction:column; height:100vh; overflow:hidden;
  transition:background var(--ease),color var(--ease);
}
a{color:var(--accent); text-decoration:none;}
a:hover{color:var(--accent-hover);}
::selection{background:var(--lgreen); color:#1A1A1A;}

/* ===== TOP BAR ===== */
.topbar{
  display:flex; align-items:center; gap:24px; padding:0 24px; height:64px;
  background:var(--bg-panel); border-bottom:1px solid var(--border); flex:none; z-index:5;
}
.brand{display:flex; align-items:center; gap:12px; white-space:nowrap; flex:none;}
.brandmark{width:28px; height:28px; border-radius:7px; background:var(--gradient); flex:none; box-shadow:0 1px 3px rgba(0,0,0,0.18);}
.brandtitle{font-weight:800; font-size:19px; letter-spacing:-0.025em; color:var(--fg);}
.brandtitle .lt{font-weight:400; color:var(--fg-2);}
.searchwrap{position:relative; flex:1; max-width:560px; margin-left:8px;}
.searchwrap svg{position:absolute; left:13px; top:50%; transform:translateY(-50%); color:var(--fg-3); pointer-events:none;}
#search{
  width:100%; height:42px; padding:0 14px 0 40px; font:inherit; font-size:15px;
  border:1px solid var(--border-2); border-radius:6px; background:var(--bg-app); color:var(--fg);
  transition:border-color var(--ease),box-shadow var(--ease);
}
#search::placeholder{color:var(--fg-3);}
#search:focus{outline:none; border-color:var(--accent); box-shadow:0 0 0 3px var(--ring);}
.controls-right{display:flex; align-items:center; gap:10px; flex:none; margin-left:auto;}
.sortwrap{display:flex; align-items:center; gap:8px;}
.sortwrap label{font-size:11px; font-weight:700; letter-spacing:var(--tracking-eyebrow); text-transform:uppercase; color:var(--fg-3);}
select{
  height:42px; padding:0 30px 0 12px; font:inherit; font-size:14px; color:var(--fg); cursor:pointer;
  border:1px solid var(--border-2); border-radius:6px; background-color:var(--bg-app);
  appearance:none;
  background-image:url("data:image/svg+xml;utf8,<svg xmlns='http://www.w3.org/2000/svg' width='12' height='12' viewBox='0 0 24 24' fill='none' stroke='%23889091' stroke-width='2.5'><path d='M6 9l6 6 6-6'/></svg>");
  background-repeat:no-repeat; background-position:right 10px center;
}
select:focus{outline:none; border-color:var(--accent); box-shadow:0 0 0 3px var(--ring);}
.iconbtn{
  height:42px; width:42px; border:1px solid var(--border-2); border-radius:6px; background:var(--bg-app); color:var(--fg-2);
  cursor:pointer; display:inline-flex; align-items:center; justify-content:center; flex:none; transition:all var(--ease);
}
.iconbtn:hover{border-color:var(--accent); color:var(--accent); background:var(--accent-soft);}
.iconbtn .moon{display:none;} .iconbtn .sun{display:block;}
:root[data-theme="dark"] .iconbtn .moon{display:block;} :root[data-theme="dark"] .iconbtn .sun{display:none;}

/* ===== GRADIENT RAIL ===== */
.rail{height:4px; background:var(--gradient); flex:none;}

/* ===== STATS STRIP ===== */
.stats{
  display:flex; align-items:stretch; background:var(--bg-panel); border-bottom:1px solid var(--border);
  padding:0 14px; flex:none; overflow-x:auto;
}
.stat{
  display:flex; flex-direction:column; gap:3px; padding:12px 18px; cursor:pointer; border:none; background:none;
  font:inherit; text-align:left; white-space:nowrap; border-bottom:3px solid transparent; transition:background var(--ease);
}
.stat:hover{background:var(--bg-hover);}
.stat.active{border-bottom-color:var(--accent); background:var(--accent-soft);}
.stat .num{font-size:22px; font-weight:700; line-height:1; letter-spacing:-0.02em; display:flex; align-items:center; gap:7px; color:var(--fg);}
.stat .lbl{font-size:11px; font-weight:700; letter-spacing:var(--tracking-eyebrow); text-transform:uppercase; color:var(--fg-3);}
.stat .dot{width:9px; height:9px; border-radius:50%; flex:none; background:var(--dot,var(--fg-3));}
.stat.alert .num{color:var(--alert);}

/* ===== APP LAYOUT ===== */
.app{flex:1; display:grid; grid-template-columns:382px 1fr; min-height:0;}
.sidebar{border-right:1px solid var(--border); background:var(--bg-panel); display:flex; flex-direction:column; min-height:0;}
.sidefilters{padding:12px 16px; border-bottom:1px solid var(--border); display:flex; gap:8px; flex:none;}
.sidefilters select{flex:1; height:36px; font-size:13px;}
.listmeta{padding:9px 18px; font-size:12px; color:var(--fg-3); border-bottom:1px solid var(--border); flex:none;}
.listmeta b{color:var(--fg); font-weight:700;}
.list{flex:1; overflow-y:auto; min-height:0;}

/* ===== LIST ROW ===== */
.row{
  display:block; width:100%; text-align:left; border:none; background:none; font:inherit; cursor:pointer;
  padding:14px 18px 14px 16px; border-bottom:1px solid var(--border); border-left:3px solid transparent;
  transition:background var(--ease); color:var(--fg);
}
.row:hover{background:var(--bg-hover);}
.row.sel{background:var(--accent-soft); border-left-color:var(--accent);}
.row-top{display:flex; align-items:center; gap:8px; margin-bottom:4px;}
.row .sdot{width:9px; height:9px; border-radius:50%; flex:none; background:var(--dot,var(--fg-3));}
.row .title{font-weight:700; font-size:14.5px; line-height:1.25; letter-spacing:-0.01em; color:var(--fg); flex:1; min-width:0;}
.row .broken{flex:none; display:inline-flex; align-items:center; gap:3px; color:var(--alert); font-size:11px; font-weight:700;}
.row-meta{display:flex; align-items:center; gap:8px; flex-wrap:wrap; font-size:12px; color:var(--fg-3);}
.row-meta .id{font-family:var(--font-mono); font-size:11.5px; color:var(--fg-2);}
.row-meta .sep{color:var(--border-2);}
.pill{font-size:10.5px; font-weight:700; letter-spacing:0.04em; text-transform:uppercase; padding:1px 8px; border-radius:999px;
  color:var(--dot,var(--fg-2)); background:color-mix(in srgb,var(--dot,var(--fg-3)) 15%,transparent);}

/* ===== DETAIL PANE ===== */
.detail{overflow-y:auto; min-height:0; background:var(--bg-app);}
.detail-inner{max-width:920px; margin:0 auto; padding:34px 44px 80px;}
.dhead{border-bottom:1px solid var(--border); padding-bottom:22px; margin-bottom:26px;}
.dhead .eyebrow{font-size:11.5px; font-weight:700; letter-spacing:var(--tracking-eyebrow); text-transform:uppercase; color:var(--accent); margin-bottom:9px; display:flex; align-items:center; gap:8px;}
.dhead .eyebrow .id{font-family:var(--font-mono); color:var(--fg-3); text-transform:none; letter-spacing:0; font-weight:500;}
.dhead h1{font-size:33px; font-weight:700; line-height:1.1; letter-spacing:-0.025em; margin:0 0 16px; color:var(--fg); text-wrap:balance;}
.badges{display:flex; align-items:center; gap:8px; flex-wrap:wrap; margin-bottom:18px;}
.badge{font-size:12px; font-weight:700; font-family:inherit; letter-spacing:0.03em; padding:4px 11px; border-radius:999px; display:inline-flex; align-items:center; gap:6px; border:1px solid transparent;}
.badge .dot{width:8px; height:8px; border-radius:50%; background:var(--dot,var(--fg-3));}
.badge.status{color:var(--dot); background:color-mix(in srgb,var(--dot) 14%,transparent); border-color:color-mix(in srgb,var(--dot) 32%,transparent);}
.badge.updated{background:var(--bg-subtle); color:var(--fg-2); border-color:var(--border);}
.badge.conf{background:var(--bg-panel); color:var(--fg-2); border-color:var(--border-2); text-transform:capitalize;}
.badge.alert{background:var(--alert-bg); color:var(--alert); border-color:var(--alert-bd);}
.summary{font-size:18px; line-height:1.55; color:var(--fg); margin:0 0 14px; text-wrap:pretty;}
.intent{font-size:14.5px; line-height:1.6; color:var(--fg-2); margin:0; padding-left:15px; border-left:2px solid var(--lgreen);}
.tags{display:flex; flex-wrap:wrap; gap:6px; margin-top:18px;}
.tag{font-size:11.5px; color:var(--fg-2); background:var(--bg-subtle); border:1px solid var(--border); padding:3px 9px; border-radius:999px;}

/* sections */
.section{margin-top:34px;}
.section > h2{
  font-size:12px; font-weight:700; letter-spacing:var(--tracking-eyebrow); text-transform:uppercase; color:var(--fg);
  margin:0 0 16px; padding-bottom:9px; border-bottom:1px solid var(--border-strong); display:flex; align-items:center; justify-content:space-between;
}
.field{margin-bottom:18px;}
.field:last-child{margin-bottom:0;}
.field .flabel{font-size:11px; font-weight:700; letter-spacing:0.08em; text-transform:uppercase; color:var(--accent); margin-bottom:7px;}
.items{display:flex; flex-direction:column; gap:5px;}

/* link/path item */
.item{
  display:flex; align-items:flex-start; gap:8px; padding:7px 9px; border-radius:6px; background:var(--bg-panel);
  border:1px solid var(--border); transition:border-color var(--ease),background var(--ease);
}
.item:hover{border-color:var(--border-2);}
.item.missing{background:var(--alert-bg); border-color:var(--alert-bd);}
.item .ic{flex:none; color:var(--fg-3); margin-top:1px;}
.item.missing .ic{color:var(--alert);}
.item .body{flex:1; min-width:0;}
.item .txt{font-family:var(--font-mono); font-size:12.5px; line-height:1.4; color:var(--fg); word-break:break-word;}
.item a.txt{color:var(--accent);}
.item a.txt:hover{color:var(--accent-hover); text-decoration:underline;}
.item.missing .txt, .item.missing a.txt{color:var(--alert);}
.item .note{font-size:11.5px; color:var(--fg-3); line-height:1.4; margin-top:3px; word-break:break-word;}
.item .miss-tag{font-size:10px; font-weight:700; letter-spacing:0.06em; text-transform:uppercase; color:var(--alert); border:1px solid var(--alert-bd); border-radius:3px; padding:1px 5px; margin-top:4px; display:inline-block;}
.copybtn{
  flex:none; border:1px solid var(--border); background:var(--bg-panel); color:var(--fg-3); cursor:pointer;
  width:26px; height:26px; border-radius:5px; display:inline-flex; align-items:center; justify-content:center; transition:all var(--ease);
}
.copybtn:hover{border-color:var(--accent); color:var(--accent); background:var(--accent-soft);}
.copybtn.done{border-color:var(--sgreen); color:var(--sgreen); background:color-mix(in srgb,var(--sgreen) 12%,transparent);}

/* plain text lists */
.plainlist{display:flex; flex-direction:column; gap:5px;}
.plainlist .pl{font-size:13.5px; line-height:1.5; color:var(--fg); padding:6px 11px; background:var(--bg-panel); border:1px solid var(--border); border-radius:6px;}
.plainlist.mono .pl{font-family:var(--font-mono); font-size:12.5px;}
.cmd{font-family:var(--font-mono); font-size:12.5px; background:var(--cmd-bg); color:var(--cmd-fg); padding:9px 12px; border-radius:6px; line-height:1.5; word-break:break-word; display:flex; gap:10px; align-items:flex-start;}
.cmd .copybtn{background:var(--cmd-btn); border-color:var(--cmd-btn-bd); color:var(--cmd-btn-fg);}
.cmd .copybtn:hover{background:var(--cmd-btn-bd); color:#fff; border-color:rgba(255,255,255,0.4);}
.related{display:flex; flex-wrap:wrap; gap:7px;}
.rel-chip{font-size:13px; font-weight:500; color:var(--accent); background:var(--accent-soft); border:1px solid var(--accent-soft); padding:5px 12px; border-radius:999px; cursor:pointer; transition:all var(--ease);}
.rel-chip:hover{border-color:var(--accent); background:var(--bg-panel);}

/* empty states */
.empty{display:flex; flex-direction:column; align-items:center; justify-content:center; height:100%; color:var(--fg-3); text-align:center; padding:40px;}
.empty svg{margin-bottom:16px; color:var(--border-2);}
.empty .et{font-size:16px; font-weight:700; color:var(--fg-2); margin-bottom:5px;}
.empty .es{font-size:14px; max-width:360px; line-height:1.5;}
.empty .gen{font-size:12px; color:var(--fg-3); margin-top:18px; font-family:var(--font-mono);}
.list-empty{padding:40px 24px; text-align:center; color:var(--fg-3); font-size:13px;}

/* scrollbars */
.list::-webkit-scrollbar,.detail::-webkit-scrollbar{width:10px;}
.list::-webkit-scrollbar-thumb,.detail::-webkit-scrollbar-thumb{background:var(--border-2); border-radius:5px; border:2px solid var(--bg-panel);}
.detail::-webkit-scrollbar-thumb{border-color:var(--bg-app);}

@media(max-width:900px){
  .app{grid-template-columns:1fr;}
  .controls-right .sortwrap label{display:none;}
}

/* ===== TRIAGE / HEALTH OVERLAY ===== */
.scrim{position:fixed; inset:0; background:rgba(0,0,0,0.55); z-index:40; display:flex; align-items:flex-start; justify-content:center; padding:48px 20px; overflow-y:auto;}
.scrim[hidden]{display:none;}
.modal{background:var(--bg-app); border:1px solid var(--border); border-radius:10px; box-shadow:0 16px 48px rgba(0,0,0,0.32); width:100%; max-width:780px; display:flex; flex-direction:column; max-height:calc(100vh - 96px); overflow:hidden;}
.modal-head{display:flex; align-items:center; gap:14px; padding:20px 24px; border-bottom:1px solid var(--border); background:var(--bg-panel); flex:none;}
.modal-head .mh-mark{width:22px; height:22px; border-radius:6px; background:var(--gradient); flex:none;}
.modal-head h2{font-size:18px; font-weight:700; letter-spacing:-0.02em; margin:0; color:var(--fg); flex:1;}
.modal-close{border:1px solid var(--border-2); background:var(--bg-app); color:var(--fg-2); width:34px; height:34px; border-radius:6px; cursor:pointer; display:inline-flex; align-items:center; justify-content:center; flex:none; transition:all var(--ease);}
.modal-close:hover{border-color:var(--alert); color:var(--alert);}
.modal-tabs{display:flex; gap:0; padding:0 24px; border-bottom:1px solid var(--border); background:var(--bg-panel); flex:none;}
.mtab{border:none; background:none; font:inherit; font-size:13px; font-weight:700; letter-spacing:0.02em; color:var(--fg-3); padding:13px 4px; margin-right:22px; cursor:pointer; border-bottom:3px solid transparent; transition:color var(--ease);}
.mtab:hover{color:var(--fg);}
.mtab.active{color:var(--accent); border-bottom-color:var(--accent);}
.mtab .badge-n{display:inline-block; min-width:18px; padding:0 5px; margin-left:6px; font-size:11px; line-height:17px; text-align:center; border-radius:999px; background:var(--bg-subtle); color:var(--fg-2);}
.mtab.active .badge-n{background:var(--accent-soft); color:var(--accent);}
.mtab.has-alert .badge-n{background:var(--alert-bg); color:var(--alert);}
.modal-body{overflow-y:auto; padding:22px 24px 28px; min-height:120px;}
.modal-intro{font-size:13.5px; line-height:1.55; color:var(--fg-2); margin:0 0 18px;}
.modal-intro code{font-family:var(--font-mono); font-size:12px; background:var(--bg-subtle); padding:1px 5px; border-radius:3px; color:var(--fg);}

.rgroup{border:1px solid var(--border); border-radius:8px; background:var(--bg-panel); margin-bottom:14px; overflow:hidden;}
.rgroup-head{display:flex; align-items:flex-start; gap:10px; padding:13px 15px; border-bottom:1px solid var(--border); flex-wrap:wrap;}
.rgroup-head .gtitle{font-weight:700; font-size:14.5px; letter-spacing:-0.01em; color:var(--fg); flex:1; min-width:200px;}
.rgroup-head .gid{font-family:var(--font-mono); font-size:11.5px; color:var(--fg-3);}
.rgroup-head .gcount{font-size:11.5px; font-weight:700; color:var(--alert); white-space:nowrap;}
.rgroup-actions{display:flex; flex-wrap:wrap; gap:7px; width:100%; margin-top:3px;}
.act{display:inline-flex; align-items:center; gap:6px; font:inherit; font-size:12px; font-weight:600; cursor:pointer; border-radius:6px; padding:6px 11px; border:1px solid var(--border-2); background:var(--bg-app); color:var(--fg-2); transition:all var(--ease);}
.act:hover{border-color:var(--accent); color:var(--accent); background:var(--accent-soft);}
.act.primary{border-color:var(--accent); color:var(--accent); background:var(--accent-soft);}
.act.primary:hover{background:var(--bg-panel);}
.act.done{border-color:var(--sgreen); color:var(--sgreen); background:color-mix(in srgb,var(--sgreen) 12%,transparent);}
.rgroup-body{padding:11px 15px 14px;}
.rgroup-body .blabel{font-size:10.5px; font-weight:700; letter-spacing:0.08em; text-transform:uppercase; color:var(--fg-3); margin:6px 0 6px;}
.bpath{display:flex; align-items:flex-start; gap:8px; font-family:var(--font-mono); font-size:12px; color:var(--alert); padding:5px 8px; border-radius:5px; background:var(--alert-bg); border:1px solid var(--alert-bd); margin-bottom:5px; word-break:break-word;}
.bpath .bfield{font-style:normal; color:var(--fg-3); font-family:var(--font-sans); font-size:11px; font-weight:700; text-transform:uppercase; letter-spacing:0.04em; flex:none;}
.refnote{font-size:12px; color:var(--fg-2); line-height:1.5; margin-top:8px; padding:8px 11px; background:var(--bg-subtle); border-radius:6px;}
.manual{font-size:12px; color:var(--fg-2); line-height:1.5; margin-top:10px; padding:10px 12px; border-left:2px solid var(--lgreen); background:var(--bg-subtle); border-radius:0 6px 6px 0;}
.manual b{color:var(--fg);}
.manual .yamlpath{font-family:var(--font-mono); font-size:11.5px; color:var(--fg); word-break:break-word;}

.health-grid{display:grid; grid-template-columns:repeat(auto-fit,minmax(150px,1fr)); gap:10px; margin-bottom:20px;}
.hcell{border:1px solid var(--border); border-radius:8px; background:var(--bg-panel); padding:13px 14px;}
.hcell .hnum{font-size:24px; font-weight:700; letter-spacing:-0.02em; color:var(--fg); line-height:1;}
.hcell.warn .hnum{color:var(--alert);} .hcell.ok .hnum{color:var(--sgreen);}
.hcell .hlbl{font-size:11px; font-weight:700; letter-spacing:0.06em; text-transform:uppercase; color:var(--fg-3); margin-top:6px;}
.hsection{margin-top:6px;}
.hsection h3{font-size:11.5px; font-weight:700; letter-spacing:var(--tracking-eyebrow); text-transform:uppercase; color:var(--fg); margin:18px 0 9px; padding-bottom:7px; border-bottom:1px solid var(--border);}
.hlist{display:flex; flex-direction:column; gap:5px;}
.hitem{font-size:12.5px; line-height:1.45; color:var(--fg); padding:7px 10px; background:var(--bg-panel); border:1px solid var(--border); border-radius:6px;}
.hitem.warn{border-color:var(--alert-bd); background:var(--alert-bg);}
.hitem .hi-mono{font-family:var(--font-mono); font-size:12px;}
.hitem .hi-id{font-family:var(--font-mono); font-size:11px; color:var(--accent); cursor:pointer;}
.hitem .hi-id:hover{text-decoration:underline;}
.modal-ok{display:flex; flex-direction:column; align-items:center; justify-content:center; padding:34px 20px; text-align:center; color:var(--fg-3);}
.modal-ok svg{color:var(--sgreen); margin-bottom:12px;}
.modal-ok .ok-t{font-size:15px; font-weight:700; color:var(--fg-2);}
</style>
</head>
<body>
<header class="topbar">
  <div class="brand">
    <span class="brandmark" aria-hidden="true"></span>
    <span class="brandtitle">Project <span class="lt">Tracker</span></span>
  </div>
  <div class="searchwrap">
    <svg width="18" height="18" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round"><circle cx="11" cy="11" r="7"></circle><path d="m21 21-4.3-4.3"></path></svg>
    <input id="search" type="search" placeholder="Search projects, paths, sessions, tags, aliases…" autocomplete="off">
  </div>
  <div class="controls-right">
    <div class="sortwrap">
      <label for="sort">Sort</label>
      <select id="sort">
        <option value="updated">Recently updated</option>
        <option value="status">Status</option>
        <option value="title">Title A–Z</option>
        <option value="broken">Broken links</option>
      </select>
    </div>
    <button class="iconbtn" id="triageBtn" title="Broken links & repository health" aria-label="Open triage">
      <svg width="19" height="19" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M3 12h4l2 5 4-12 2 7h6"></path></svg>
    </button>
    <button class="iconbtn" id="themeToggle" title="Toggle light / dark theme" aria-label="Toggle theme">
      <svg class="sun" width="19" height="19" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><circle cx="12" cy="12" r="4"></circle><path d="M12 2v2M12 20v2M4.9 4.9l1.4 1.4M17.7 17.7l1.4 1.4M2 12h2M20 12h2M4.9 19.1l1.4-1.4M17.7 6.3l1.4-1.4"></path></svg>
      <svg class="moon" width="19" height="19" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M12 3a6 6 0 0 0 9 9 9 9 0 1 1-9-9Z"></path></svg>
    </button>
  </div>
</header>
<div class="rail"></div>
<div class="stats" id="stats"></div>
<div class="app">
  <aside class="sidebar">
    <div class="sidefilters">
      <select id="confidence"></select>
      <select id="tag"></select>
    </div>
    <div class="listmeta" id="listmeta"></div>
    <div class="list" id="list" role="listbox" tabindex="0" aria-label="Project records"></div>
  </aside>
  <main class="detail" id="detail"></main>
</div>

<script id="tracker-data" type="application/json">
__TRACKER_JSON__
</script>
<script id="tracker-meta" type="application/json">
__TRACKER_META__
</script>
<script>
var GENERATED_AT = "__GENERATED_AT__";
var records = JSON.parse(document.getElementById("tracker-data").textContent);
var TRACKER_META; try{ TRACKER_META = JSON.parse(document.getElementById("tracker-meta").textContent); }catch(e){ TRACKER_META = null; }
</script>
<script>
/* ============================================================
   HHMI Project Tracker — front-end logic
   Data is injected as `records` (array) + `GENERATED_AT` (string)
   ============================================================ */
(function(){
"use strict";

/* ---------- status system (colors come from theme CSS vars) ---------- */
var STATUS = {
  active:         {label:"Active",         cvar:"--c-active"},
  stable:         {label:"Stable",         cvar:"--c-stable"},
  needs_cleanup:  {label:"Needs cleanup",  cvar:"--c-cleanup"},
  pending_triage: {label:"Pending triage", cvar:"--c-pending"},
  legacy_context: {label:"Legacy context", cvar:"--c-legacy"},
  archived:       {label:"Archived",       cvar:"--c-archived"}
};
function statusMeta(s){ return STATUS[s] || {label:s||"—", cvar:"--fg-3"}; }
function dotStyle(s){ return 'style="--dot:var('+statusMeta(s).cvar+')"'; }
var STATUS_ORDER = ["active","stable","needs_cleanup","pending_triage","legacy_context","archived"];

/* ---------- helpers ---------- */
function asArray(v){ if(Array.isArray(v)) return v; if(v===undefined||v===null||v==="") return []; return [String(v)]; }
function esc(v){ return String(v==null?"":v).replace(/[&<>"']/g,function(c){return {"&":"&amp;","<":"&lt;",">":"&gt;","\"":"&quot;","'":"&#39;"}[c];}); }
function el(html){ var t=document.createElement("template"); t.innerHTML=html.trim(); return t.content.firstChild; }

var SEARCH_FIELDS = ["id","title","status","confidence","summary","code_intent","project_root","artifact_root",
  "tags","aliases","confirmed_code_paths","possible_code_paths","artifact_paths","code_refs","report_refs",
  "entry_points","manual_run_commands","expected_inputs","expected_outputs","dependencies","session_refs",
  "cleanup_notes","related_records","source_file","_link_search"];
function searchText(r){ return SEARCH_FIELDS.map(function(f){return asArray(r[f]).join(" ");}).join(" ").toLowerCase(); }

/* count broken (exists===false) links across a record's _links */
function brokenCount(r){
  var n=0, L=r._links||{};
  Object.keys(L).forEach(function(k){
    asArray(L[k]).forEach(function(it){ if(it && typeof it==="object" && it.exists===false) n++; });
  });
  return n;
}
function tdate(r){ var t=Date.parse(r.updated); return isNaN(t)?0:t; }

records.forEach(function(r){ r._broken = brokenCount(r); r._search = searchText(r); });

/* ---------- state ---------- */
var state = { q:"", status:"", confidence:"", tag:"", sort:"updated", sel:null };

/* ---------- icons ---------- */
var IC = {
  folder:'<svg width="15" height="15" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.75" stroke-linecap="round" stroke-linejoin="round"><path d="M4 20h16a2 2 0 0 0 2-2V8a2 2 0 0 0-2-2h-7.9a2 2 0 0 1-1.69-.9L9.6 3.9A2 2 0 0 0 7.93 3H4a2 2 0 0 0-2 2v13c0 1.1.9 2 2 2Z"/></svg>',
  file:'<svg width="15" height="15" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.75" stroke-linecap="round" stroke-linejoin="round"><path d="M14 2H6a2 2 0 0 0-2 2v16a2 2 0 0 0 2 2h12a2 2 0 0 0 2-2V8z"/><path d="M14 2v6h6"/></svg>',
  pattern:'<svg width="15" height="15" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.75" stroke-linecap="round" stroke-linejoin="round"><path d="M4 7V5a1 1 0 0 1 1-1h2M4 17v2a1 1 0 0 0 1 1h2M17 4h2a1 1 0 0 1 1 1v2M17 20h2a1 1 0 0 0 1-1v-2"/><path d="M8 12h8"/></svg>',
  web:'<svg width="15" height="15" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.75" stroke-linecap="round" stroke-linejoin="round"><circle cx="12" cy="12" r="9"/><path d="M3 12h18M12 3a14 14 0 0 1 0 18M12 3a14 14 0 0 0 0 18"/></svg>',
  session:'<svg width="15" height="15" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.75" stroke-linecap="round" stroke-linejoin="round"><path d="M21 15a2 2 0 0 1-2 2H7l-4 4V5a2 2 0 0 1 2-2h14a2 2 0 0 1 2 2z"/></svg>',
  text:'<svg width="15" height="15" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.75" stroke-linecap="round" stroke-linejoin="round"><path d="M4 7V4h16v3M9 20h6M12 4v16"/></svg>',
  copy:'<svg width="14" height="14" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.9" stroke-linecap="round" stroke-linejoin="round"><rect x="9" y="9" width="13" height="13" rx="2"/><path d="M5 15H4a2 2 0 0 1-2-2V4a2 2 0 0 1 2-2h9a2 2 0 0 1 2 2v1"/></svg>',
  check:'<svg width="14" height="14" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.4" stroke-linecap="round" stroke-linejoin="round"><path d="M20 6 9 17l-5-5"/></svg>',
  warn:'<svg width="13" height="13" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="m21.7 18-8-14a2 2 0 0 0-3.4 0l-8 14A2 2 0 0 0 4 21h16a2 2 0 0 0 1.7-3Z"/><path d="M12 9v4M12 17h.01"/></svg>',
  empty:'<svg width="56" height="56" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.4" stroke-linecap="round" stroke-linejoin="round"><path d="M4 20h16a2 2 0 0 0 2-2V8a2 2 0 0 0-2-2h-7.9a2 2 0 0 1-1.69-.9L9.6 3.9A2 2 0 0 0 7.93 3H4a2 2 0 0 0-2 2v13c0 1.1.9 2 2 2Z"/></svg>'
};
function iconFor(kind){ return IC[kind] || IC.file; }

/* ---------- detail field model ---------- */
/* link = render via _links objects with text fallback; list = plain text bullets */
var SECTIONS = [
  {title:"Locations", fields:[
    {f:"project_root", l:"Project root", t:"link"},
    {f:"related_project_roots", l:"Related project roots", t:"link"},
    {f:"source_roots", l:"Source roots", t:"link"},
    {f:"artifact_root", l:"Artifact root", t:"link"},
    {f:"related_artifact_roots", l:"Related artifact roots", t:"link"},
    {f:"self_registration_paths", l:"Self-registration manifest", t:"link"},
    {f:"parent_record", l:"Parent record", t:"rel"},
    {f:"source_file", l:"Source YAML", t:"link"}
  ]},
  {title:"Code", fields:[
    {f:"confirmed_code_paths", l:"Confirmed code", t:"link"},
    {f:"possible_code_paths", l:"Possible code", t:"link"},
    {f:"code_refs", l:"Code references", t:"link"},
    {f:"root_scripts", l:"Root scripts", t:"link"},
    {f:"entry_points", l:"Entry points", t:"mono"},
    {f:"manual_run_commands", l:"Run commands", t:"cmd"}
  ]},
  {title:"Artifacts & outputs", fields:[
    {f:"artifact_folder_summary", l:"Artifact folders", t:"link"},
    {f:"generated_data_refs", l:"Generated data", t:"link", hideIfSummary:true},
    {f:"metadata_refs", l:"Metadata", t:"link", hideIfSummary:true},
    {f:"figure_source_refs", l:"Figure source", t:"link", hideIfSummary:true},
    {f:"figure_raster_refs", l:"Figure raster", t:"link", hideIfSummary:true},
    {f:"figure_vector_refs", l:"Figure vector", t:"link", hideIfSummary:true},
    {f:"log_refs", l:"Logs", t:"link", hideIfSummary:true},
    {f:"validation_refs", l:"Validation", t:"link", hideIfSummary:true},
    {f:"other_artifact_refs", l:"Other artifacts", t:"link", hideIfSummary:true},
    {f:"artifact_paths", l:"Artifact paths", t:"link"},
    {f:"report_refs", l:"Reports", t:"link"}
  ]},
  {title:"Workflow", fields:[
    {f:"expected_inputs", l:"Expected inputs", t:"list"},
    {f:"expected_outputs", l:"Expected outputs", t:"list"},
    {f:"dependencies", l:"Dependencies", t:"mono"}
  ]},
  {title:"Sessions", fields:[
    {f:"session_refs", l:"Codex sessions", t:"link"}
  ]},
  {title:"Cleanup & relations", fields:[
    {f:"cleanup_notes", l:"Cleanup notes", t:"list"},
    {f:"related_records", l:"Related records", t:"rel"},
    {f:"aliases", l:"Aliases", t:"list"}
  ]}
];

/* ---------- render: stats strip ---------- */
function renderStats(){
  var counts={}; STATUS_ORDER.forEach(function(s){counts[s]=0;});
  var broken=0;
  records.forEach(function(r){ if(counts[r.status]!=null) counts[r.status]++; else counts[r.status]=1; broken+=r._broken; });
  var host=document.getElementById("stats");
  host.innerHTML="";
  var all=document.createElement("button");
  all.className="stat"+(state.status===""?" active":"");
  all.innerHTML='<span class="num">'+records.length+'</span><span class="lbl">All projects</span>';
  all.onclick=function(){ state.status=""; render(); };
  host.appendChild(all);
  STATUS_ORDER.forEach(function(s){
    if(!counts[s]) return;
    var m=statusMeta(s);
    var b=document.createElement("button");
    b.className="stat"+(state.status===s?" active":"");
    b.innerHTML='<span class="num"><span class="dot" '+dotStyle(s)+'></span>'+counts[s]+'</span><span class="lbl">'+esc(m.label)+'</span>';
    b.onclick=function(){ state.status=(state.status===s?"":s); render(); };
    host.appendChild(b);
  });
  var bk=document.createElement("button");
  bk.className="stat alert";
  bk.innerHTML='<span class="num">'+broken+'</span><span class="lbl">Broken links</span>';
  bk.title="Open broken-link triage";
  bk.onclick=function(){ openOverlay("broken"); };
  host.appendChild(bk);
}

/* ---------- filtering + sorting ---------- */
function filtered(){
  var out=records.filter(function(r){
    if(state.status && r.status!==state.status) return false;
    if(state.confidence && r.confidence!==state.confidence) return false;
    if(state.tag && asArray(r.tags).indexOf(state.tag)===-1) return false;
    if(state.q && r._search.indexOf(state.q)===-1) return false;
    return true;
  });
  var s=state.sort;
  out.sort(function(a,b){
    if(s==="title") return String(a.title).localeCompare(b.title);
    if(s==="broken") return b._broken-a._broken || tdate(b)-tdate(a);
    if(s==="status"){ var d=STATUS_ORDER.indexOf(a.status)-STATUS_ORDER.indexOf(b.status); return d || String(a.title).localeCompare(b.title); }
    return tdate(b)-tdate(a) || String(a.title).localeCompare(b.title); /* updated */
  });
  return out;
}

/* ---------- render: list ---------- */
function renderList(rows){
  var list=document.getElementById("list");
  document.getElementById("listmeta").innerHTML='<b>'+rows.length+'</b> of '+records.length+' record'+(records.length===1?"":"s");
  if(!rows.length){ list.innerHTML='<div class="list-empty">No records match the current filters.</div>'; return; }
  list.innerHTML="";
  rows.forEach(function(r){
    var m=statusMeta(r.status);
    var row=document.createElement("button");
    row.className="row"+(state.sel===r.id?" sel":"");
    row.setAttribute("data-id",r.id);
    row.setAttribute("role","option");
    var broken = r._broken ? '<span class="broken" title="'+r._broken+' broken path reference'+(r._broken===1?"":"s")+'">'+IC.warn+r._broken+'</span>' : '';
    row.innerHTML=
      '<div class="row-top"><span class="sdot" '+dotStyle(r.status)+'></span>'+
        '<span class="title">'+esc(r.title)+'</span>'+broken+'</div>'+
      '<div class="row-meta">'+
        '<span class="pill" '+dotStyle(r.status)+'>'+esc(m.label)+'</span>'+
        '<span class="id">'+esc(r.id)+'</span>'+
        '<span class="sep">·</span><span>'+esc(r.updated)+'</span>'+
      '</div>';
    row.onclick=function(){ select(r.id); };
    list.appendChild(row);
  });
}

/* ---------- render: detail ---------- */
function renderItemLink(it){
  if(it==null) return "";
  if(typeof it!=="object"){
    return '<div class="item"><span class="ic">'+IC.text+'</span><div class="body"><span class="txt">'+esc(it)+'</span></div></div>';
  }
  var text=esc(it.text||it.path||it.href||"");
  var missing = it.exists===false;
  var kind = it.kind||"path";
  var inner = it.href
    ? '<a class="txt" href="'+esc(it.href)+'" title="'+esc(it.path||"")+'" target="_blank" rel="noreferrer">'+text+'</a>'
    : '<span class="txt" title="'+esc(it.path||"")+'">'+text+'</span>';
  var note = it.note ? '<div class="note">'+esc(it.note)+'</div>' : '';
  var misstag = missing ? '<span class="miss-tag">missing on disk</span>' : '';
  var copy = it.path ? '<button class="copybtn" data-copy="'+esc(it.path)+'" title="Copy path">'+IC.copy+'</button>' : '';
  return '<div class="item'+(missing?" missing":"")+'"><span class="ic">'+iconFor(kind)+'</span>'+
    '<div class="body">'+inner+misstag+note+'</div>'+copy+'</div>';
}
function linkItems(r,field){
  var linked = (r._links && r._links[field]) ? asArray(r._links[field]) : null;
  if(linked && linked.length) return linked;
  /* fallback: plain values as text items */
  return asArray(r[field]).map(function(v){ return v; });
}
function renderField(r,fd){
  var hasSummary = !!(r._links && r._links.artifact_folder_summary && asArray(r._links.artifact_folder_summary).length);
  if(fd.hideIfSummary && hasSummary) return "";
  if(fd.f==="artifact_folder_summary" && !hasSummary) return "";
  var vals;
  if(fd.t==="link"){
    vals = linkItems(r,fd.f);
  } else {
    vals = asArray(r[fd.f]);
  }
  vals = vals.filter(function(v){ return v!=null && v!==""; });
  if(!vals.length) return "";
  var body;
  if(fd.t==="link"){
    body='<div class="items">'+vals.map(renderItemLink).join("")+'</div>';
  } else if(fd.t==="cmd"){
    body=vals.map(function(v){ var s=String(v); return '<div class="cmd"><span>'+esc(s)+'</span><button class="copybtn" data-copy="'+esc(s)+'" title="Copy command">'+IC.copy+'</button></div>'; }).join("");
  } else if(fd.t==="rel"){
    body='<div class="related">'+vals.map(function(v){ var id=String(v); var exists=records.some(function(x){return x.id===id;}); return '<button class="rel-chip" data-goto="'+esc(id)+'"'+(exists?"":' style="cursor:default;opacity:.7"')+'>'+esc(id)+'</button>'; }).join("")+'</div>';
  } else if(fd.t==="mono"){
    body='<div class="plainlist mono">'+vals.map(function(v){return '<div class="pl">'+esc(v)+'</div>';}).join("")+'</div>';
  } else {
    body='<div class="plainlist">'+vals.map(function(v){return '<div class="pl">'+esc(v)+'</div>';}).join("")+'</div>';
  }
  return '<div class="field"><div class="flabel">'+esc(fd.l)+'</div>'+body+'</div>';
}
function renderDetail(r){
  var d=document.getElementById("detail");
  if(!r){
    var gen = (typeof GENERATED_AT!=="undefined" && GENERATED_AT.indexOf("__")!==0) ? '<div class="gen">Views generated '+esc(GENERATED_AT)+'</div>' : '';
    d.innerHTML='<div class="empty">'+IC.empty+'<div class="et">Select a project</div><div class="es">Choose a record from the list to view its code, artifacts, sessions, and cleanup state.</div>'+gen+'</div>';
    return;
  }
  var m=statusMeta(r.status);
  var html='<div class="detail-inner">';
  html+='<div class="dhead">';
  html+='<div class="eyebrow">'+esc(m.label)+' <span class="id">· '+esc(r.id)+'</span></div>';
  html+='<h1>'+esc(r.title)+'</h1>';
  html+='<div class="badges">';
  html+='<span class="badge status" '+dotStyle(r.status)+'><span class="dot"></span>'+esc(m.label)+'</span>';
  html+='<span class="badge conf">'+esc(r.confidence)+' confidence</span>';
  html+='<span class="badge updated">Updated '+esc(r.updated)+'</span>';
  if(r._broken) html+='<button class="badge alert" data-open-triage="1" style="cursor:pointer" title="Open triage for this project">'+IC.warn+' '+r._broken+' broken link'+(r._broken===1?"":"s")+'</button>';
  html+='</div>';
  if(r.summary) html+='<p class="summary">'+esc(r.summary)+'</p>';
  if(r.code_intent) html+='<p class="intent">'+esc(r.code_intent)+'</p>';
  if(asArray(r.tags).length) html+='<div class="tags">'+asArray(r.tags).map(function(t){return '<span class="tag">'+esc(t)+'</span>';}).join("")+'</div>';
  html+='</div>';

  SECTIONS.forEach(function(sec){
    var inner = sec.fields.map(function(fd){ return renderField(r,fd); }).join("");
    if(!inner.trim()) return;
    html+='<section class="section"><h2>'+esc(sec.title)+'</h2>'+inner+'</section>';
  });
  html+='</div>';
  d.innerHTML=html;
  d.scrollTop=0;
}

/* ---------- selection ---------- */
function select(id, fromKey){
  state.sel=id;
  document.querySelectorAll(".row").forEach(function(el){ el.classList.toggle("sel", el.getAttribute("data-id")===id); });
  var r=records.filter(function(x){return x.id===id;})[0];
  renderDetail(r);
  if(fromKey){
    var sel=document.querySelector(".row.sel");
    if(sel){ var p=sel.parentElement; var top=sel.offsetTop, bot=top+sel.offsetHeight; if(top<p.scrollTop) p.scrollTop=top; else if(bot>p.scrollTop+p.clientHeight) p.scrollTop=bot-p.clientHeight; }
  }
}

/* ---------- main render ---------- */
function render(){
  renderStats();
  var rows=filtered();
  renderList(rows);
  /* keep selection valid */
  if(state.sel && !rows.some(function(r){return r.id===state.sel;})){
    /* selection filtered out — keep detail but no highlight */
  }
  if(!state.sel && rows.length){ /* don't auto-select; show empty prompt */ }
}

/* ---------- selects ---------- */
function uniq(field){
  var s={}; records.forEach(function(r){ asArray(r[field]).forEach(function(v){ if(v) s[v]=1; }); });
  return Object.keys(s).sort(function(a,b){return a.localeCompare(b);});
}
function fillSelect(id,label,vals){
  var e=document.getElementById(id);
  e.innerHTML='<option value="">'+label+'</option>'+vals.map(function(v){return '<option value="'+esc(v)+'">'+esc(v)+'</option>';}).join("");
}

/* ---------- events ---------- */
document.getElementById("search").addEventListener("input",function(e){ state.q=e.target.value.trim().toLowerCase(); render(); });
document.getElementById("sort").addEventListener("change",function(e){ state.sort=e.target.value; render(); });
document.getElementById("confidence").addEventListener("change",function(e){ state.confidence=e.target.value; render(); });
document.getElementById("tag").addEventListener("change",function(e){ state.tag=e.target.value; render(); });

/* ---------- clipboard ---------- */
function copyText(txt){
  txt=String(txt==null?"":txt);
  if(navigator.clipboard&&navigator.clipboard.writeText) return navigator.clipboard.writeText(txt).catch(function(){fallbackCopy(txt);});
  fallbackCopy(txt); return Promise.resolve();
}
function fallbackCopy(txt){ var ta=document.createElement("textarea"); ta.value=txt; ta.style.position="fixed"; ta.style.opacity="0"; document.body.appendChild(ta); ta.select(); try{document.execCommand("copy");}catch(_){} document.body.removeChild(ta); }
function flashCopy(btn){
  if(btn.classList.contains("copybtn")){
    btn.classList.add("done"); var old=btn.innerHTML; btn.innerHTML=IC.check;
    setTimeout(function(){ btn.classList.remove("done"); btn.innerHTML=old; },1100); return;
  }
  var lbl=btn.querySelector(".act-label");
  if(lbl){ var prev=lbl.textContent; btn.classList.add("done"); lbl.textContent="Copied"; setTimeout(function(){ btn.classList.remove("done"); lbl.textContent=prev; },1100); }
  else { btn.classList.add("done"); setTimeout(function(){ btn.classList.remove("done"); },1100); }
}
function gotoRecord(id){
  if(!records.some(function(x){return x.id===id;})) return;
  state.status=""; state.confidence=""; state.tag=""; state.q="";
  var s=document.getElementById("search"); if(s) s.value="";
  document.getElementById("confidence").value=""; document.getElementById("tag").value="";
  render(); select(id);
}

/* global click delegation: copy / goto / open-triage */
document.addEventListener("click",function(e){
  var cp=e.target.closest&&e.target.closest("[data-copy]");
  if(cp){ copyText(cp.getAttribute("data-copy")||""); flashCopy(cp); e.preventDefault(); return; }
  var ot=e.target.closest&&e.target.closest("[data-open-triage]");
  if(ot){ openOverlay("broken", state.sel); e.preventDefault(); return; }
  var go=e.target.closest&&e.target.closest("[data-goto]");
  if(go){ var id=go.getAttribute("data-goto"); if(records.some(function(x){return x.id===id;})){ closeOverlay(); gotoRecord(id); } }
});

/* keyboard nav on list */
document.getElementById("list").addEventListener("keydown",function(e){
  if(e.key!=="ArrowDown"&&e.key!=="ArrowUp") return;
  e.preventDefault();
  var rows=filtered();
  if(!rows.length) return;
  var idx=rows.findIndex(function(r){return r.id===state.sel;});
  if(e.key==="ArrowDown") idx=Math.min(rows.length-1, idx+1<0?0:idx+1);
  else idx=Math.max(0, idx<=0?0:idx-1);
  if(idx<0) idx=0;
  select(rows[idx].id, true);
});
/* global "/" focuses search */
document.addEventListener("keydown",function(e){
  if(e.key==="/"&&document.activeElement!==document.getElementById("search")){ e.preventDefault(); document.getElementById("search").focus(); }
});

/* ============================================================
   TRIAGE & HEALTH OVERLAY
   ============================================================ */
var ROOT_FIELDS={project_root:1,related_project_roots:1,source_roots:1,artifact_root:1,related_artifact_roots:1};
var FIELD_LABELS={project_root:"Project root",related_project_roots:"Related project root",source_roots:"Source root",
  artifact_root:"Artifact root",related_artifact_roots:"Related artifact root",source_file:"Source YAML"};
SECTIONS.forEach(function(s){ s.fields.forEach(function(fd){ if(!FIELD_LABELS[fd.f]) FIELD_LABELS[fd.f]=fd.l; }); });
function fieldLabel(f){ return FIELD_LABELS[f]||f; }

function trackerRel(){ return (TRACKER_META&&TRACKER_META.trackerRel) ? TRACKER_META.trackerRel : "docs\\project_tracker"; }
function repairCmd(id){ return "& '.\\"+trackerRel()+"\\tools\\Repair-TrackerLinks.ps1' -Id '"+id+"'"; }
function repairApplyCmd(id){ return "& '.\\"+trackerRel()+"\\tools\\Repair-TrackerLinks.ps1' -Id '"+id+"' -Apply"; }
function regenCmd(){ return "& '.\\"+trackerRel()+"\\tools\\Generate-TrackerViews.ps1'"; }
function yamlPath(r){ var L=r._links&&r._links.source_file; if(L&&L[0]&&L[0].path) return L[0].path; return r.source_file||""; }

function recordBroken(r){
  var L=r._links||{}, roots=[], refs=[];
  Object.keys(L).forEach(function(f){
    asArray(L[f]).forEach(function(it){
      if(it&&typeof it==="object"&&it.exists===false){
        var rec={field:f,label:fieldLabel(f),text:it.text||it.path||"",path:it.path||"",note:it.note||""};
        if(ROOT_FIELDS[f]) roots.push(rec); else refs.push(rec);
      }
    });
  });
  return {roots:roots,refs:refs,total:roots.length+refs.length};
}
function totalBroken(){ var n=0; records.forEach(function(r){ n+=r._broken; }); return n; }
function nowMs(){ var t=Date.parse((TRACKER_META&&TRACKER_META.generatedAt)||GENERATED_AT); if(isNaN(t)) t=Date.now(); return t; }
var STALE_DAYS=90;
function staleRecords(){
  var now=nowMs(), out=[];
  records.forEach(function(r){ var t=tdate(r); if(!t) return; var days=Math.floor((now-t)/86400000); if(days>=STALE_DAYS) out.push({r:r,days:days}); });
  out.sort(function(a,b){return b.days-a.days;});
  return out;
}

/* ----- overlay shell ----- */
var overlay=null, overlayTab="broken", overlayFocus=null;
function buildOverlay(){
  if(overlay) return;
  overlay=document.createElement("div");
  overlay.className="scrim"; overlay.id="overlay"; overlay.hidden=true;
  overlay.innerHTML=
    '<div class="modal" role="dialog" aria-modal="true" aria-label="Triage">'+
      '<div class="modal-head"><span class="mh-mark"></span><h2 id="modalTitle">Triage &amp; repair</h2>'+
        '<button class="modal-close" id="modalClose" aria-label="Close">'+
          '<svg width="18" height="18" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.2" stroke-linecap="round"><path d="M18 6 6 18M6 6l12 12"/></svg></button></div>'+
      '<div class="modal-tabs" id="modalTabs"></div>'+
      '<div class="modal-body" id="modalBody"></div>'+
    '</div>';
  document.body.appendChild(overlay);
  overlay.addEventListener("click",function(e){ if(e.target===overlay) closeOverlay(); });
  overlay.querySelector("#modalClose").addEventListener("click",closeOverlay);
  overlay.querySelector("#modalTabs").addEventListener("click",function(e){
    var t=e.target.closest&&e.target.closest(".mtab"); if(!t) return; overlayTab=t.getAttribute("data-tab"); renderOverlay();
  });
}
function openOverlay(tab,focusId){ buildOverlay(); overlayTab=tab||"broken"; overlayFocus=focusId||null; overlay.hidden=false; document.body.style.overflow="hidden"; renderOverlay(); }
function closeOverlay(){ if(overlay){ overlay.hidden=true; overlayFocus=null; document.body.style.overflow=""; } }
document.addEventListener("keydown",function(e){ if(e.key==="Escape"&&overlay&&!overlay.hidden) closeOverlay(); });

function renderOverlay(){
  var nb=totalBroken();
  var stale=staleRecords();
  var hyg=0;
  if(TRACKER_META&&TRACKER_META.counts){ var c=TRACKER_META.counts; hyg=(c.untrackedRepoDirs||0)+(c.untrackedRootScripts||0)+(c.untrackedAgentDirs||0)+(c.unlinkedSessions||0)+(c.selfRegIssues||0)+(c.relativeRefIssues||0); }
  var healthN=hyg+stale.length;
  overlay.querySelector("#modalTabs").innerHTML=
    '<button class="mtab'+(overlayTab==="broken"?" active":"")+(nb?" has-alert":"")+'" data-tab="broken">Broken links<span class="badge-n">'+nb+'</span></button>'+
    '<button class="mtab'+(overlayTab==="health"?" active":"")+(healthN?" has-alert":"")+'" data-tab="health">Repository health<span class="badge-n">'+healthN+'</span></button>';
  overlay.querySelector("#modalBody").innerHTML = overlayTab==="health" ? healthHtml() : brokenHtml();
  if(overlayFocus&&overlayTab==="broken"){
    var g=overlay.querySelector('.rgroup[data-id="'+overlayFocus+'"]');
    if(g) g.scrollIntoView({block:"center"});
    overlayFocus=null;
  } else { overlay.querySelector("#modalBody").scrollTop=0; }
}

function brokenHtml(){
  var groups=records.map(function(r){ return {r:r,b:recordBroken(r)}; }).filter(function(g){return g.b.total>0;});
  groups.sort(function(a,b){ return b.b.total-a.b.total; });
  if(!groups.length){
    return '<div class="modal-ok"><svg width="40" height="40" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round"><path d="M20 6 9 17l-5-5"/></svg><div class="ok-t">No broken links. Every tracked path resolves on disk.</div></div>';
  }
  var html='<p class="modal-intro">A path is "broken" when its file or folder no longer exists. The usual cause is a moved <b>root</b> folder — fixing one root re-resolves all the references beneath it. Run the repair command to get a suggested new path (it fuzzy-searches the repo and <code>E:\\AgentSpace</code>), or fix the source YAML by hand. After fixing, regenerate: <code>'+esc(regenCmd())+'</code></p>';
  groups.forEach(function(g){
    var r=g.r, b=g.b, yp=yamlPath(r);
    html+='<div class="rgroup" data-id="'+esc(r.id)+'">';
    html+='<div class="rgroup-head"><span class="gtitle">'+esc(r.title)+'</span><span class="gid">'+esc(r.id)+'</span><span class="gcount">'+b.total+' broken</span>';
    html+='<div class="rgroup-actions">'+
      '<button class="act primary" data-copy="'+esc(repairCmd(r.id))+'">'+IC.copy+'<span class="act-label">Copy repair command</span></button>'+
      (yp?'<button class="act" data-copy="'+esc(yp)+'">'+IC.copy+'<span class="act-label">Copy YAML path</span></button>':'')+
      '<button class="act" data-goto="'+esc(r.id)+'">'+IC.text+'<span class="act-label">Open project</span></button>'+
    '</div></div>';
    html+='<div class="rgroup-body">';
    if(b.roots.length){
      html+='<div class="blabel">Unresolved roots ('+b.roots.length+')</div>';
      b.roots.forEach(function(it){ html+='<div class="bpath"><span class="bfield">'+esc(it.label)+'</span><span>'+esc(it.text)+'</span></div>'; });
    }
    if(b.refs.length){
      html+='<div class="refnote"><b>'+b.refs.length+'</b> reference'+(b.refs.length===1?"":"s")+' below the root'+(b.roots.length?" — these usually resolve automatically once the root above is corrected.":" are unresolved. Check whether the artifact folder moved or was deleted.")+'</div>';
    }
    html+='<div class="manual"><b>Manual fix</b> (if the folder moved somewhere the search can\u2019t find, or was intentionally removed): open the source YAML and edit the '+(b.roots.length?esc(b.roots.map(function(x){return x.label.toLowerCase();}).filter(function(v,i,a){return a.indexOf(v)===i;}).join(" / ")):"relevant")+' field'+(b.roots.length>1?"s":"")+', then regenerate.';
    if(yp) html+='<div class="yamlpath">'+esc(yp)+'</div>';
    html+='</div>';
    html+='</div></div>';
  });
  return html;
}

function healthHtml(){
  var nb=totalBroken(), stale=staleRecords();
  var c=(TRACKER_META&&TRACKER_META.counts)||null;
  var html='';
  html+='<div class="health-grid">';
  html+='<div class="hcell"><div class="hnum">'+records.length+'</div><div class="hlbl">Tracked records</div></div>';
  html+='<div class="hcell'+(nb?" warn":" ok")+'"><div class="hnum">'+nb+'</div><div class="hlbl">Broken links</div></div>';
  if(c){
    html+='<div class="hcell'+(c.untrackedRepoDirs?" warn":" ok")+'"><div class="hnum">'+(c.untrackedRepoDirs||0)+'</div><div class="hlbl">Untracked repo dirs</div></div>';
    html+='<div class="hcell'+(c.untrackedAgentDirs?" warn":" ok")+'"><div class="hnum">'+(c.untrackedAgentDirs||0)+'</div><div class="hlbl">Untracked AgentSpace dirs</div></div>';
    html+='<div class="hcell'+(c.untrackedRootScripts?" warn":" ok")+'"><div class="hnum">'+(c.untrackedRootScripts||0)+'</div><div class="hlbl">Untracked root scripts</div></div>';
    html+='<div class="hcell'+(c.relativeRefIssues?" warn":" ok")+'"><div class="hnum">'+(c.relativeRefIssues||0)+'</div><div class="hlbl">Relative-ref issues</div></div>';
    html+='<div class="hcell'+(c.selfRegIssues?" warn":" ok")+'"><div class="hnum">'+(c.selfRegIssues||0)+'</div><div class="hlbl">Self-registration issues</div></div>';
    html+='<div class="hcell'+(c.unlinkedSessions?" warn":" ok")+'"><div class="hnum">'+(c.unlinkedSessions||0)+'</div><div class="hlbl">Unlinked sessions</div></div>';
  }
  html+='<div class="hcell'+(stale.length?" warn":" ok")+'"><div class="hnum">'+stale.length+'</div><div class="hlbl">Stale ('+STALE_DAYS+'d+)</div></div>';
  html+='</div>';

  /* stale */
  html+='<div class="hsection"><h3>Stale records — not reviewed in '+STALE_DAYS+'+ days</h3>';
  if(!stale.length){ html+='<div class="hitem">All records reviewed within the last '+STALE_DAYS+' days.</div>'; }
  else { html+='<div class="hlist">'+stale.map(function(s){ var m=statusMeta(s.r.status); return '<div class="hitem"><span class="hi-id" data-goto="'+esc(s.r.id)+'">'+esc(s.r.id)+'</span> &middot; '+esc(s.r.title)+' &middot; <b>'+s.days+' days</b> ('+esc(m.label)+', updated '+esc(s.r.updated)+')</div>'; }).join("")+'</div>'; }
  html+='</div>';

  /* hygiene issue lists from meta */
  if(c){
    var iss=(TRACKER_META&&TRACKER_META.issues)||{};
    var blocks=[
      ["Untracked repo top-level directories",iss.untrackedRepoDirs],
      ["Untracked root code scripts",iss.untrackedRootScripts],
      ["Untracked E:\\AgentSpace directories",iss.untrackedAgentDirs],
      ["Unlinked Codex sessions",iss.unlinkedSessions],
      ["Self-registration issues",iss.selfRegIssues],
      ["Relative-reference issues",iss.relativeRefIssues]
    ];
    var anyIssues=blocks.some(function(b){return asArray(b[1]).length;});
    if(anyIssues){
      blocks.forEach(function(bl){ var items=asArray(bl[1]); if(!items.length) return;
        html+='<div class="hsection"><h3>'+esc(bl[0])+'</h3><div class="hlist">'+items.map(function(x){return '<div class="hitem warn"><span class="hi-mono">'+esc(x)+'</span></div>';}).join("")+'</div></div>';
      });
    }
  } else {
    html+='<div class="hsection"><h3>Repository scan</h3><div class="hitem">Untracked-folder and hygiene scans appear here once views are regenerated with the updated <span class="hi-mono">Generate-TrackerViews.ps1</span>.</div></div>';
  }
  html+='<div class="hsection"><h3>Regenerate views</h3><div class="hitem">After any fix, refresh all generated views: <span class="hi-mono">'+esc(regenCmd())+'</span></div></div>';
  return html;
}

/* ---------- theme toggle (default = system, choice persisted) ---------- */
function resolvedTheme(){
  var s; try{ s=localStorage.getItem("pt-theme"); }catch(e){}
  if(s==="light"||s==="dark") return s;
  return (window.matchMedia && matchMedia("(prefers-color-scheme:dark)").matches) ? "dark" : "light";
}
function applyTheme(){ document.documentElement.setAttribute("data-theme", resolvedTheme()); }
var themeBtn=document.getElementById("themeToggle");
if(themeBtn){
  themeBtn.addEventListener("click",function(){
    var next = resolvedTheme()==="dark" ? "light" : "dark";
    try{ localStorage.setItem("pt-theme", next); }catch(e){}
    applyTheme();
  });
}
if(window.matchMedia){
  matchMedia("(prefers-color-scheme:dark)").addEventListener("change",function(){
    var s; try{ s=localStorage.getItem("pt-theme"); }catch(e){}
    if(s!=="light"&&s!=="dark") applyTheme();
  });
}
applyTheme();

var triageBtn=document.getElementById("triageBtn");
if(triageBtn) triageBtn.addEventListener("click",function(){ openOverlay("broken"); });

/* ---------- init ---------- */
fillSelect("confidence","All confidence",uniq("confidence"));
fillSelect("tag","All tags",uniq("tags"));
render();
})();

</script>
</body>
</html>

'@
    $html = $htmlTemplate.Replace("__TRACKER_JSON__", $json).Replace("__TRACKER_META__", $metaJson).Replace("__GENERATED_AT__", $generatedAt)
    Set-Content -LiteralPath (Join-Path $TrackerRoot "dashboard.html") -Value $html -Encoding UTF8

    $md = New-Object System.Collections.Generic.List[string]
    $md.Add("# Project Tracker Index")
    $md.Add("")
    $md.Add("_Generated from YAML records on $generatedAt._")
    $md.Add("")
    $md.Add("Canonical records live in `docs/project_tracker/projects/` and pending records live in `docs/project_tracker/inbox/`.")
    $md.Add("")
    $md.Add("| ID | Title | Status | Confidence | Summary | Code | Artifacts |")
    $md.Add("| --- | --- | --- | --- | --- | --- | --- |")
    foreach ($record in $records) {
        $codeItems = @()
        $codeItems += @(Get-FieldList $record "confirmed_code_paths")
        $codeItems += @(Get-FieldList $record "possible_code_paths")
        $code = $codeItems -join "<br>"
        $artifacts = (Get-FieldList $record "artifact_paths") -join "<br>"
        $md.Add("| $(Escape-MarkdownCell (Get-FieldText $record "id")) | $(Escape-MarkdownCell (Get-FieldText $record "title")) | $(Escape-MarkdownCell (Get-FieldText $record "status")) | $(Escape-MarkdownCell (Get-FieldText $record "confidence")) | $(Escape-MarkdownCell (Get-FieldText $record "summary")) | $(Escape-MarkdownCell $code) | $(Escape-MarkdownCell $artifacts) |")
    }
    $md.Add("")
    $md.Add("Open `dashboard.html` for the searchable browser view.")
    Set-Content -LiteralPath (Join-Path $TrackerRoot "PROJECT_INDEX.md") -Value $md -Encoding UTF8

    $csvRows = $records | ForEach-Object {
        [pscustomobject]@{
            id = Get-FieldText $_ "id"
            title = Get-FieldText $_ "title"
            status = Get-FieldText $_ "status"
            confidence = Get-FieldText $_ "confidence"
            updated = Get-FieldText $_ "updated"
            tags = (Get-FieldList $_ "tags") -join "; "
            aliases = (Get-FieldList $_ "aliases") -join "; "
            self_registration_paths = (Get-FieldList $_ "self_registration_paths") -join "; "
            parent_record = Get-FieldText $_ "parent_record"
            project_root = Get-FieldText $_ "project_root"
            related_project_roots = (Get-FieldList $_ "related_project_roots") -join "; "
            source_roots = (Get-FieldList $_ "source_roots") -join "; "
            artifact_root = Get-FieldText $_ "artifact_root"
            related_artifact_roots = (Get-FieldList $_ "related_artifact_roots") -join "; "
            summary = Get-FieldText $_ "summary"
            confirmed_code_paths = (Get-FieldList $_ "confirmed_code_paths") -join "; "
            possible_code_paths = (Get-FieldList $_ "possible_code_paths") -join "; "
            artifact_paths = (Get-FieldList $_ "artifact_paths") -join "; "
            code_refs = (Get-FieldList $_ "code_refs") -join "; "
            generated_data_refs = (Get-FieldList $_ "generated_data_refs") -join "; "
            metadata_refs = (Get-FieldList $_ "metadata_refs") -join "; "
            figure_source_refs = (Get-FieldList $_ "figure_source_refs") -join "; "
            figure_raster_refs = (Get-FieldList $_ "figure_raster_refs") -join "; "
            figure_vector_refs = (Get-FieldList $_ "figure_vector_refs") -join "; "
            report_refs = (Get-FieldList $_ "report_refs") -join "; "
            log_refs = (Get-FieldList $_ "log_refs") -join "; "
            validation_refs = (Get-FieldList $_ "validation_refs") -join "; "
            other_artifact_refs = (Get-FieldList $_ "other_artifact_refs") -join "; "
            root_scripts = (Get-FieldList $_ "root_scripts") -join "; "
            entry_points = (Get-FieldList $_ "entry_points") -join "; "
            session_refs = (Get-FieldList $_ "session_refs") -join "; "
            cleanup_notes = (Get-FieldList $_ "cleanup_notes") -join "; "
            source_file = Get-FieldText $_ "source_file"
        }
    }
    $csvRows | Export-Csv -LiteralPath (Join-Path $TrackerRoot "project_index.csv") -NoTypeInformation -Encoding UTF8
}

if (-not $CheckOnly) {
    $coverage = New-Object System.Collections.Generic.List[string]
    $coverage.Add("# Project Tracker Coverage Report")
    $coverage.Add("")
    $coverage.Add("_Generated on $generatedAt._")
    $coverage.Add("")
    $coverage.Add("## Summary")
    $coverage.Add("")
    $coverage.Add("- Records parsed: $($records.Count)")
    $coverage.Add("- Untracked repo top-level directories: $($untrackedRepoDirs.Count)")
    $coverage.Add("- Untracked root code scripts: $($untrackedRootScripts.Count)")
    $coverage.Add("- Untracked E:\AgentSpace directories: $($untrackedAgentDirs.Count)")
    $coverage.Add("- Unlinked Codex session-index entries: $($untrackedSessions.Count)")
    $coverage.Add("- Self-registration issues: $($selfRegistrationIssues.Count)")
    $coverage.Add("- Relative reference issues: $($relativeReferenceIssues.Count)")
    $coverage.Add("")
    $ignoredText = ($ignoredTopDirs | ForEach-Object { "``$_``" }) -join ", "
    $coverage.Add("Ignored legacy/context directories: $ignoredText.")
    $coverage.Add("")
    foreach ($section in @(
        @{Title="Untracked Repo Top-Level Directories"; Items=$untrackedRepoDirs},
        @{Title="Untracked Root Code Scripts"; Items=$untrackedRootScripts},
        @{Title="Untracked E:\AgentSpace Directories"; Items=$untrackedAgentDirs},
        @{Title="Unlinked Codex Sessions"; Items=$untrackedSessions},
        @{Title="Self-Registration Issues"; Items=$selfRegistrationIssues},
        @{Title="Relative Reference Issues"; Items=$relativeReferenceIssues}
    )) {
        $coverage.Add("## $($section.Title)")
        $coverage.Add("")
        if ($section.Items.Count -eq 0) {
            $coverage.Add("- None")
        } else {
            foreach ($item in $section.Items) {
                $coverage.Add("- $item")
            }
        }
        $coverage.Add("")
    }
    Set-Content -LiteralPath (Join-Path $TrackerRoot "coverage_report.md") -Value $coverage -Encoding UTF8
}

Write-Host "Validated $($records.Count) tracker records."
if (-not $CheckOnly) {
    Write-Host "Generated dashboard.html, PROJECT_INDEX.md, project_index.csv, and coverage_report.md."
}
