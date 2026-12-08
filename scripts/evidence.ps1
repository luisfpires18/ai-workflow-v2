# Visual evidence of a PR (uses $Repo, $default). Read from "## Evidence" in its body: a "Head:" line and "- ref | criterion | kind | windows" lines.
function Get-Manifest([string]$body) {
    $n = 0; $section = [regex]::Match(($body -replace '(?s)<!--.*?-->'), '(?ms)^## *Evidence *\r?$(.*?)(?=^## |\z)').Groups[1].Value
    $items = @(foreach ($line in [regex]::Matches($section, '(?m)^ *[-*] +(.+?)\r?$')) {
        $p = @($line.Groups[1].Value -split '\|' | ForEach-Object { $_.Trim().Trim('`<>') })
        if ($p[0] -ne 'None') { @{ n = ++$n; ref = $p[0]; criterion = "$($p[1])"; kind = "$($p[2])".ToLower(); windows = "$($p[3])" } }
    })
    @{ head = [regex]::Match($section, '(?m)^Head: *`?([0-9a-f]{7,40})').Groups[1].Value; items = $items }
}

function Test-VisualRequired([string[]]$labels, [string]$triageLog, [string]$body) {   # fails closed: only triage can say "none"
    $labels -contains 'evidence:visual' -or (Get-Result $triageLog 'EVIDENCE') -ne 'none' -or (Get-Manifest $body).items.Count -gt 0
}

# Seconds to sample from a clip of $d seconds, from $windows like "0.4-0.9, 2.0-2.5". Throws why it cannot.
function Get-FrameTimes([double]$d, [string]$windows) {
    if (-not $windows) { if ($d -gt 2.5) { throw "is $d s long and needs time windows" }; $windows = "0-$d" }
    $times = @(foreach ($w in $windows -split ',') {
        $a, $b = [double[]]($w -split '-')
        if ($a -ge $b -or $a -ge $d -or $b -gt $d + 0.05) { throw "has the window '$w' outside its $d s" }
        $last = [math]::Max(2, [math]::Min(7, [math]::Ceiling(($b - $a) / 0.25)))   # 3 to 8 frames
        $end = [math]::Max(0.0, [math]::Min($b, $d - 0.05)); if ($end -lt $a) { throw "has the window '$w' in its last 50 ms, which has no frame" }
        0..$last | ForEach-Object { [math]::Round($a + ($end - $a) * $_ / $last, 3) }
    }) | Sort-Object -Unique
    if ($times.Count -gt 24) { throw 'needs more than 24 frames; narrow its windows' } else { $times }
}

# Copies the evidence into $dir. Returns @{ items; head; park (nobody can review it); reject (stale or malformed, the fixer repairs it) }.
function Get-Evidence([int]$issue, [int]$pr, [string]$dir) {
    $view = gh pr view $pr --json headRefOid,body | ConvertFrom-Json; $m = Get-Manifest $view.body
    $r = @{ items = $m.items; head = $view.headRefOid; park = ''; reject = '' }
    if (-not $m.items.Count) { $r.park = 'Visual evidence is required, but the PR lists none under `## Evidence`.'; return $r }
    if (-not (Get-Command ffmpeg -ErrorAction SilentlyContinue)) { $r.park = 'Evidence cannot be read: `ffmpeg` is not installed.'; return $r }
    $null = git fetch origin --quiet; $null = git checkout -q "issue-$issue"; $null = git pull -q --ff-only
    if ((git rev-parse HEAD) -ne $r.head) { $r.park = "Cannot check out the PR head $($r.head)."; return $r }
    $current = $m.head -and $(git merge-base --is-ancestor $m.head $r.head; $LASTEXITCODE -eq 0)
    $refs = @($m.items | ForEach-Object { $_.ref })
    if (-not $current -or @(git diff --name-only "$($m.head)..$($r.head)" | Where-Object { $refs -notcontains $_ })) {
        $r.reject = "Stale evidence: ``Head: $($m.head)`` is not the commit under review ($($r.head)). Capture it again and update ``## Evidence``."; return $r
    }
    New-Item -ItemType Directory -Force $dir | Out-Null
    $added = @(git diff --name-only --diff-filter=d "origin/$default...HEAD")
    foreach ($i in $m.items) {
        if ($i.kind -notin 'visual', 'audio', 'timing') { $r.reject = "Evidence ``$($i.ref)`` needs a kind: visual, audio or timing."; return $r }
        if ($i.ref -like 'check:*') { if ($i.kind -ne 'visual') { continue }; $r.reject = "Evidence ``$($i.ref)`` is visual: it needs an image or video, a test cannot show it."; return $r }
        if ($i.kind -ne 'visual') { $r.reject = "Evidence ``$($i.ref)`` is $($i.kind): it needs a ``check:`` test, a recording or file does not prove it."; return $r }
        $src = ''
        if ($i.ref -match '^https://github\.com/([\w.-]+/[\w.-]+)/releases/download/([^/]+)/([^/?#]+)$') {
            $from = $Matches[1]; $tag = [uri]::UnescapeDataString($Matches[2]); $name = [uri]::UnescapeDataString($Matches[3])
            gh release download $tag --repo $from -p $name -D "$dir\download$($i.n)" | Out-Null
            if ($LASTEXITCODE -eq 0) { $src = "$dir\download$($i.n)\$name" }
        } elseif ($i.ref -notmatch '\.\.' -and ($i.ref -like ".evidence/issue-$issue/*" -or $added -contains $i.ref)) {
            $src = Join-Path $Repo $i.ref   # nothing else on this PC may reach a reviewer
        }
        if (-not $src -or -not (Test-Path -LiteralPath $src -PathType Leaf) -or -not (Get-Item -LiteralPath $src -Force).Length) {
            $r.park = "Evidence ``$($i.ref)`` is missing, empty or could not be downloaded."; return $r }
        $ext = [IO.Path]::GetExtension($src).ToLower(); $file = "$($i.n)$ext"   # short names: they go on a command line
        Copy-Item -LiteralPath $src "$dir\$file"; $i.files = @($file); $i.sha256 = (Get-FileHash "$dir\$file").Hash.ToLower()
        ffmpeg -v error -xerror -i "$dir\$file" -f null -
        $clip = $ext -match '^\.(mp4|webm|mov|mkv|gif)$'
        if ($LASTEXITCODE -ne 0 -or -not ($clip -or $ext -match '^\.(png|jpe?g|webp)$')) { $r.park = "Evidence ``$($i.ref)`` cannot be read as an image or video."; return $r }
        if (-not $clip) { continue }
        try { $times = @(Get-FrameTimes ([double](ffprobe -v error -show_entries format=duration -of csv=p=0 "$dir\$file")) $i.windows) }
        catch { $r.reject = "Evidence ``$($i.ref)`` $($_.Exception.Message)."; return $r }
        $i.files = @($times | ForEach-Object { "$($i.n)-t$([int]($_ * 1000))ms.png"; ffmpeg -v error -y -ss "$_" -i "$dir\$file" -frames:v 1 "$dir\$($i.n)-t$([int]($_ * 1000))ms.png" })
        if (@($i.files | Where-Object { -not (Test-Path "$dir\$_") })) { $r.park = "Evidence ``$($i.ref)``: ffmpeg could not cut its frames."; return $r }
    }
    $r
}

function Test-CheckPassed([string]$name, [string]$log) {   # only a reported pass counts: absent, skipped or failed proves nothing
    $hits = @($log -split "`n" | ForEach-Object { $_ -replace '^.*\t\S+Z ' } |   # the prefix of `gh run view --log`
        Where-Object { $name -and $_ -match "(?<!\w)$([regex]::Escape($name))(?!\w)" } | ForEach-Object { $_.Replace($name, '') })
    [bool]($hits -match '(?i)\b(ok|pass|passed)\b|[\u2713\u2714\u221A]') -and -not ($hits -match '(?i)\b(not (ok|pass\w*)|fail\w*|skip\w*|todo|error)\b')
}

function Add-EvidenceExclude([string]$repo) {   # captures under .evidence/ are never committed, and outlive the worktree
    $file = Join-Path (git -C $repo rev-parse --path-format=absolute --git-common-dir) 'info\exclude'
    if (@(Get-Content $file -ErrorAction SilentlyContinue) -notcontains '.evidence/') { Add-Content $file "`n.evidence/" }
}
function Save-Evidence([string]$repo, [string]$logDir) { if (Test-Path "$repo\.evidence") { Copy-Item -Recurse "$repo\.evidence" "$logDir\worktree-evidence-$(Get-Date -Format 'yyyyMMdd-HHmmss')" } }
