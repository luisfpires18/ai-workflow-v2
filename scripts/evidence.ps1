# Visual evidence of a PR: what it lists, whether it is current, the copies and frames reviewers get.
# Dot-sourced by run.ps1 (uses its $Repo, $default).

# The "Head:" line and the "- ref | criterion | kind | windows" lines under "## Evidence" of a PR body.
function Get-Manifest([string]$body) {
    $section = [regex]::Match(($body -replace '(?s)<!--.*?-->'), '(?ms)^##[ \t]*Evidence[ \t]*\r?$(.*?)(?=^##[ \t]|\z)').Groups[1].Value
    $n = 0
    $items = @(foreach ($line in [regex]::Matches($section, '(?m)^[ \t]*[-*][ \t]+(.+?)\r?$')) {
        $p = @($line.Groups[1].Value -split '\|' | ForEach-Object { $_.Trim().Trim('`<>') })
        if ($p[0] -ne 'None') { @{ n = ++$n; ref = $p[0]; criterion = "$($p[1])"; kind = "$($p[2])".ToLower(); windows = "$($p[3])" } }
    })
    @{ head = [regex]::Match($section, '(?m)^Head:\s*`?([0-9a-f]{7,40})').Groups[1].Value; items = $items }
}

# Fails closed: only a triage answer of "none" says an issue needs no evidence, and nothing in the issue or PR does.
function Test-VisualRequired([string[]]$labels, [string]$triageLog, [string]$body) {
    ($labels -contains 'evidence:visual') -or (Get-Result $triageLog 'EVIDENCE') -ne 'none' -or (Get-Manifest $body).items.Count -gt 0
}

# Timestamps to sample from a clip of $d seconds, $windows like "0.4-0.9, 2.0-2.5". Returns @{ times } or @{ error }.
function Get-FrameTimes([double]$d, [string]$windows) {
    $given = [bool]$windows.Trim()
    if (-not $given) {
        if ($d -gt 2.5) { return @{ error = "is $d s long and needs time windows" } }
        $windows = "0-$d"
    }
    $times = @(); $spans = @()
    foreach ($w in $windows -split ',') {
        if ($w -notmatch '^\s*(\d+(?:\.\d+)?)\s*-\s*(\d+(?:\.\d+)?)\s*$') { return @{ error = "has the unreadable window '$w'" } }
        $a = [double]$Matches[1]; $b = [double]$Matches[2]
        if ($a -ge $b -or $a -ge $d -or $b -gt $d + 0.05) { return @{ error = "has the window '$w' outside its $d s" } }
        $spans += , @($a, $b)
        $count = [math]::Max(3, [math]::Min(8, [math]::Ceiling(($b - $a) / 0.25) + 1))
        $end = [math]::Min($b, $d - 0.05)   # there is no frame at the very end
        for ($i = 0; $i -lt $count; $i++) { $times += [math]::Round($a + ($end - $a) * $i / ($count - 1), 3) }
    }
    if ($given) {   # context outside the windows
        foreach ($t in 0.1, 0.5, 0.9 | ForEach-Object { [math]::Round($d * $_, 3) }) {
            if (-not ($spans | Where-Object { $t -ge $_[0] -and $t -le $_[1] })) { $times += $t }
        }
    }
    $times = @($times | Sort-Object -Unique)
    if ($times.Count -gt 24) { return @{ error = 'needs more than 24 frames; narrow its windows' } }
    @{ times = $times }
}

# Copies the evidence into $dir, bound to the PR head. Returns @{ items; head; park; reject }.
# park: missing or unreadable, so nobody can review it. reject: stale or a wrong manifest, which the fixer can repair.
function Get-Evidence([int]$issue, [int]$pr, [string]$dir) {
    $view = gh pr view $pr --json headRefOid,body | ConvertFrom-Json
    $m = Get-Manifest $view.body
    $r = @{ items = $m.items; head = $view.headRefOid; park = ''; reject = '' }
    if (-not $m.items.Count) { $r.park = 'Visual evidence is required, but the PR lists none under `## Evidence`.'; return $r }
    if (-not (Get-Command ffmpeg -ErrorAction SilentlyContinue)) { $r.park = 'Evidence cannot be read: `ffmpeg` is not installed.'; return $r }
    git fetch origin --quiet | Out-Null
    git checkout -q "issue-$issue" | Out-Null
    git pull -q --ff-only | Out-Null
    if ((git rev-parse HEAD) -ne $r.head) { $r.park = "Cannot check out the PR head $($r.head)."; return $r }

    $current = [bool]$m.head
    if ($current) { git merge-base --is-ancestor $m.head $r.head; $current = $LASTEXITCODE -eq 0 }
    $refs = @($m.items | ForEach-Object { $_.ref })
    if (-not $current -or @(git diff --name-only "$($m.head)..$($r.head)" | Where-Object { $refs -notcontains $_ })) {
        $r.reject = "Stale evidence: ``Head: $($m.head)`` is not the commit under review ($($r.head)). Capture it again and update ``## Evidence``."
        return $r
    }

    New-Item -ItemType Directory -Force $dir | Out-Null
    $added = @(git diff --name-only --diff-filter=d "origin/$default...HEAD")
    try {
        foreach ($i in $m.items) {
            if ($i.kind -notin 'visual', 'audio', 'timing') { $r.reject = "Evidence ``$($i.ref)`` needs a kind: visual, audio or timing."; return $r }
            if ($i.ref -like 'check:*') { continue }
            $src = ''; $download = "$dir\download$($i.n)"
            if ($i.ref -match '^https://github\.com/([\w.-]+/[\w.-]+)/releases/download/([^/]+)/([^/?#]+)$') {
                $from = $Matches[1]; $tag = [uri]::UnescapeDataString($Matches[2]); $name = [uri]::UnescapeDataString($Matches[3])
                gh release download $tag --repo $from -p $name -D $download | Out-Null
                if ($LASTEXITCODE -eq 0) { $src = "$download\$name" }
            } elseif ($i.ref -notmatch '\.\.' -and ($i.ref -like ".evidence/issue-$issue/*" -or $added -contains $i.ref)) {
                $src = Join-Path $Repo $i.ref   # nothing else on this PC may reach a reviewer
            }
            if (-not $src -or -not (Test-Path -LiteralPath $src -PathType Leaf) -or -not (Get-Item -LiteralPath $src -Force).Length) {
                $r.park = "Evidence ``$($i.ref)`` is missing, empty or could not be downloaded."; return $r
            }
            $ext = [IO.Path]::GetExtension($src).ToLower()
            $file = "$($i.n)$ext"   # short names: they go on a command line
            Copy-Item -LiteralPath $src "$dir\$file"
            if (Test-Path $download) { Remove-Item -Recurse -Force $download }
            $i.files = @($file); $i.sha256 = (Get-FileHash "$dir\$file").Hash.ToLower()
            $i.type = switch -regex ($ext) { '^\.(png|jpe?g|webp)$' { 'image' } '^\.(mp4|webm|mov|mkv|gif)$' { 'clip' } '^\.(wav|mp3|ogg|flac|m4a)$' { 'sound' } }
            if ($i.type) { ffmpeg -v error -xerror -i "$dir\$file" -f null - }
            if (-not $i.type -or $LASTEXITCODE -ne 0) { $r.park = "Evidence ``$($i.ref)`` cannot be read as an image, video or sound."; return $r }
            if ($i.kind -ne 'visual') { continue }
            if ($i.type -eq 'sound') { $r.reject = "Evidence ``$($i.ref)`` is a sound, not something visual."; return $r }
            if ($i.type -eq 'clip') {
                $s = Get-FrameTimes ([double](ffprobe -v error -show_entries format=duration -of csv=p=0 "$dir\$file")) $i.windows
                if ($s.error) { $r.reject = "Evidence ``$($i.ref)`` $($s.error)."; return $r }
                $i.frames = @(Export-Frames "$dir\$file" $s.times $dir $i.n)
                if ($i.frames.Count -ne $s.times.Count) { $r.park = "Evidence ``$($i.ref)``: ffmpeg could not cut its frames."; return $r }
            }
        }
    } finally { ConvertTo-Json -Depth 4 @{ head = $r.head; items = $m.items } | Set-Content "$dir\manifest.json" -Encoding UTF8 }
    $r
}

function Export-Frames([string]$clip, [double[]]$times, [string]$dir, [int]$n) {
    foreach ($t in $times) {
        $name = "$n-t$([int]($t * 1000))ms.png"
        ffmpeg -v error -y -ss "$t" -i $clip -frames:v 1 "$dir\$name"
        if (Test-Path "$dir\$name") { $name }
    }
}

# True only when the log reports the named test as passed. A name that is absent, skipped or failed proves nothing.
function Test-CheckPassed([string]$name, [string]$log) {
    $hits = @($log -split "`n" | ForEach-Object { $_ -replace '^.*\t\S+Z ' } |   # `gh run view --log` prefixes
        Where-Object { $_ -match "(?<!\w)$([regex]::Escape($name))(?!\w)" } | ForEach-Object { $_.Replace($name, '') })
    [bool]($hits -match '(?i)\b(ok|pass|passed)\b|[✓✔√]') -and -not ($hits -match '(?i)\b(not ok|fail\w*|skip\w*|todo|error)\b')
}

# Captures under .evidence/ are never committed, and are kept with the logs when the worktree goes.
function Add-EvidenceExclude([string]$repo) {
    $file = Join-Path (git -C $repo rev-parse --path-format=absolute --git-common-dir) 'info\exclude'
    if (@(Get-Content $file -ErrorAction SilentlyContinue) -notcontains '.evidence/') { Add-Content $file "`n.evidence/" }
}
function Save-Evidence([string]$repo, [string]$logDir) {
    if (Test-Path "$repo\.evidence") { Copy-Item -Recurse "$repo\.evidence" (Join-Path $logDir ('worktree-evidence-' + (Get-Date -Format 'yyyyMMdd-HHmmss'))) }
}
