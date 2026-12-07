# PR loop and visual gate with fakes: no GitHub, no agents. Dot-sourced by run-tests.ps1 (uses Check, $scripts).
. (Join-Path $scripts 'lib.ps1'); . (Join-Path $scripts 'review.ps1'); . (Join-Path $scripts 'gates.ps1')

# --- the PR loop ---
function gh { $global:calls += "$args"; $global:LASTEXITCODE = 0 }
function Say { }; function Start-Sleep { }; function Leave-Branch { }
function Invoke-Checks { $global:checks }
function Invoke-Agent { 0 }
function Get-Review { $v, $global:verdicts = $global:verdicts; @{ verdict = $v; reviewer = 'codex'; log = 'l' } }
function Invoke-Claude { $global:fixes++ }
function Get-Issue { @{ labelNames = @() } }
function New-SubIssue { $global:calls += 'sub-issue'; 7 }
function Get-LogTail { 'F' }
function Get-Prompt { 'p' }
function Loop([string[]]$verdicts = 'accept', [string[]]$labels = @(), [string]$failing = '') {
    $global:calls = @(); $global:fixes = 0; $global:verdicts = $verdicts; $global:checks = $failing
    Invoke-PrLoop 1 5 @{ labelNames = $labels } @{ review = $true; fix = 2 } 'sonnet' 'text' 'base'
}
function Merges { @($global:calls -match '^pr merge').Count }

Check 'loop: accept returns no reason' (Loop) ''
Check 'loop: accept merges once' (Merges) 1
Check 'loop: major then accept merges' "$(Loop 'major', 'accept')|$(Merges)" '|1'
Check 'loop: major opens a sub-issue and calls the fixer' "$(@($global:calls -eq 'sub-issue').Count)|$global:fixes" '1|1'
Check 'loop: minor is fixed once without a new review' "$(Loop 'minor', 'never')|$global:fixes|$(Merges)|$($global:verdicts)" '|1|1|never'
Check 'loop: failing checks park after the fix cap' "$((Loop -failing 'boom') -match 'after 2 fix rounds')|$global:fixes|$(Merges)" 'True|2|0'
Check 'loop: high risk waits for the owner' "$(Loop -labels 'risk:high')|$(Merges)|$(@($global:calls -match 'add-label needs-human').Count)" '|0|1'

# --- evidence.ps1 ---
. (Join-Path $scripts 'evidence.ps1')
$fixtures = Join-Path $PSScriptRoot 'fixtures'
$log = Join-Path $env:TEMP "wf-triage-$PID.log"
Set-Content $log "reason`nSIZE: small`nEVIDENCE: none"
Check 'required: triage none' (Test-VisualRequired @() $log '') $false
Check 'required: label' (Test-VisualRequired 'evidence:visual' $log '') $true
Check 'required: PR lists evidence' (Test-VisualRequired @() $log "## Evidence`n- a.png | x | visual") $true
Check 'required: PR says None' (Test-VisualRequired @() $log "## Evidence`n`nNone`n") $false
Set-Content $log 'EVIDENCE: visual'
Check 'required: triage visual, also for a small issue' (Test-VisualRequired 'size:small' $log "## Evidence`nNone") $true
Remove-Item $log
Check 'required: no triage answer counts as required' (Test-VisualRequired @() $log '') $true
$m = Get-Manifest "## Evidence`r`n<!-- - <ref> | x | visual -->`r`nHead: ``abc1234```r`n- ``a.mp4`` | jumps | Visual | 0.4-0.9, 2-2.5`r`n- check:t | speed | timing`r`n## Decisions`r`n- no"
Check 'manifest: head, items, comments and later sections ignored' "$($m.head)|$($m.items.Count)|$($m.items[0].ref)|$($m.items[0].kind)|$($m.items[0].windows)|$($m.items[1].n)" 'abc1234|2|a.mp4|visual|0.4-0.9, 2-2.5|2'

$t = (Get-FrameTimes 1.2 '').times
Check 'frames: a 1.2 s clip gives 6 times inside it' "$($t.Count)|$($t[0] -ge 0)|$($t[-1] -lt 1.2)" '6|True|True'
Check 'frames: window plus 3 context' (Get-FrameTimes 60 '10-11').times.Count 8
Check 'frames: context inside a window is dropped' (Get-FrameTimes 60 '25-35').times.Count 10
Check 'frames: long clip needs windows' ([bool](Get-FrameTimes 60 '').error) $true
Check 'frames: window past the end' ([bool](Get-FrameTimes 5 '4-9').error) $true
Check 'frames: more than 24' ([bool](Get-FrameTimes 60 '1-3,5-7,9-11,13-15').error) $true

Check 'check: passing line' (Test-CheckPassed 'jump height' "ok   jump height`n") $true
Check 'check: CI log line of a failing-case test' (Test-CheckPassed 'fails on error' "test`tRun`t2026-01-01T10:00:00Z PASS fails on error") $true
Check 'check: absent' (Test-CheckPassed 'jump height' 'ok   other') $false
Check 'check: name without a result' (Test-CheckPassed 'jump height' 'collected jump height') $false
Check 'check: skipped' (Test-CheckPassed 'jump height' 'ok 3 - jump height # SKIP') $false
Check 'check: failed once' (Test-CheckPassed 'jump height' "ok jump height`nFAIL jump height") $false

# collection in a throwaway repository, with a fake gh
$tmp = Join-Path $env:TEMP "wf-evidence-$PID"; $Repo = "$tmp\work"; $default = 'master'
$prev = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
New-Item -ItemType Directory -Force $tmp | Out-Null
function Git2 { cmd /c "git -C `"$Repo`" -c user.name=t -c user.email=t@t $args 2>nul" }
cmd /c "git init -q --bare -b master `"$tmp\origin.git`" 2>nul & git clone -q `"$tmp\origin.git`" `"$Repo`" 2>nul"
Git2 checkout -q -B master; Git2 commit -q --allow-empty -m base; Git2 push -q -u origin master; Git2 checkout -q -b issue-1
Copy-Item "$fixtures\good.png" "$Repo\shot.png"; Git2 add shot.png; Git2 commit -q -m work; Git2 push -q -u origin issue-1
$head = Git2 rev-parse HEAD
New-Item -ItemType Directory "$Repo\.evidence\issue-1" | Out-Null
Copy-Item "$fixtures\short.mp4" "$Repo\.evidence\issue-1\clip.mp4"
Set-Content "$Repo\.evidence\issue-1\empty.png" $null -NoNewline
Add-EvidenceExclude $Repo
Check 'captures never show as changes' "$(Git2 status --porcelain)" ''
Push-Location $Repo
$realFfmpeg = [bool](Get-Command ffmpeg -ErrorAction SilentlyContinue)
if (-not $realFfmpeg) {
    Write-Host 'skip real frames: ffmpeg is not installed'
    function ffprobe { '1.2' }
    function ffmpeg { if ("$args" -match '\.png$') { Set-Content $args[-1] 'x' }; $global:LASTEXITCODE = 0 }
}
function gh {
    $global:calls += "$args"; $global:LASTEXITCODE = 0
    if ("$args" -match '^pr view') { @{ headRefOid = $head; body = $global:body } | ConvertTo-Json }
    if ("$args" -match '^release download') {
        if ("$args" -match 'gone') { $global:LASTEXITCODE = 1; return }
        New-Item -ItemType Directory $args[-1] | Out-Null; Copy-Item "$fixtures\defect.png" (Join-Path $args[-1] 'r.png')
    }
}
$round = 0
function Collect([string[]]$lines, [string]$at = $head) {
    $global:calls = @(); $global:body = "## Evidence`nHead: $at`n" + ($lines -join "`n")
    $script:round++; Get-Evidence 1 5 "$tmp\ev$script:round"
}
$e = Collect '- shot.png | a | visual', '- https://github.com/other/repo/releases/download/v1/r.png | b | visual', '- .evidence/issue-1/clip.mp4 | c | visual'
Check 'collect: PR file, release asset and local capture' "$($e.park)$($e.reject)|$($e.head -eq $head)|$(@($e.items | Where-Object { $_.sha256.Length -eq 64 }).Count)" '|True|3'
Check 'collect: the asset comes from the repository in its URL' (@($global:calls -match 'release download v1 --repo other/repo -p r\.png').Count) 1
Check 'collect: 6 frames named by millisecond' "$($e.items[2].frames.Count)|$($e.items[2].frames[0])|$(Test-Path "$tmp\ev1\$($e.items[2].frames[5])")" '6|3-t0ms.png|True'
Check 'collect: manifest kept beside the copies' (Test-Path "$tmp\ev1\manifest.json") $true
Check 'collect: none listed parks' ([bool](Collect 'None').park) $true
foreach ($c in @('absent', '- .evidence/issue-1/no.png | a | visual'), @('empty', '- .evidence/issue-1/empty.png | a | visual'),
        @('not added by the PR', '- ../origin.git/HEAD | a | visual'), @('failed download', '- https://github.com/o/r/releases/download/gone/r.png | a | visual')) {
    Check "collect: $($c[0]) parks" ((Collect $c[1]).park -match 'missing') $true
}
Check 'collect: a commit of only the evidence file keeps it current' (Collect '- shot.png | a | visual' (Git2 rev-parse HEAD~1)).reject ''
Check 'collect: any other commit after Head makes it stale' ((Collect '- .evidence/issue-1/clip.mp4 | a | visual' (Git2 rev-parse HEAD~1)).reject -match 'Stale') $true
Check 'collect: no kind is a manifest error' ((Collect '- shot.png | a').reject -match 'kind') $true

New-Item -ItemType Directory "$tmp\logs" | Out-Null
try { throw 'interrupted' } catch { } finally { Save-Evidence $Repo "$tmp\logs" }
Check 'captures are copied out of the worktree' (Test-Path "$tmp\logs\worktree-evidence-*\issue-1\clip.mp4") $true
Pop-Location
if (-not $realFfmpeg) { Remove-Item function:ffmpeg, function:ffprobe }
$ErrorActionPreference = $prev
