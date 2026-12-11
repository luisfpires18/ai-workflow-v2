# PR loop and visual gate with fakes: no GitHub, no agents. Dot-sourced by run-tests.ps1 (uses Check, $scripts).
. (Join-Path $scripts 'lib.ps1'); . (Join-Path $scripts 'review.ps1'); . (Join-Path $scripts 'gates.ps1'); . (Join-Path $scripts 'evidence.ps1')
$base = Join-Path $env:TEMP "wf-loop-$PID"; $default = 'master'

# --- the PR loop ---
function gh {
    $global:calls += "$args"; $global:LASTEXITCODE = 0
    if ($global:ghFail -and "$args" -match $global:ghFail) { $global:LASTEXITCODE = 1; return }
    if ("$args" -match 'baseRefName') { $global:prBase }
    elseif ("$args" -match 'headRefOid') { $h, $global:heads = $global:heads; if ($h) { $h } else { 'abc' } }
    elseif ("$args" -match '^pr merge') { $global:LASTEXITCODE = [int]$global:mergeCode } elseif ("$args" -match '^run list') { '99' } elseif ("$args" -match '^run view') { "t`tRun`t2026-01-01T00:00:00Z ok speed" }
}
function Say { }; function Start-Sleep { }; function Leave-Branch { }
function Invoke-Checks { $global:checks }
function Invoke-Agent { $c, $global:codes = $global:codes; [int]$c }
function Get-HeadProblem { $d, $global:dirty = $global:dirty; $d }
function Get-Review { $global:ladder = "$args" -replace '.*-Round (\d+).*', '$1'; $v, $global:verdicts = $global:verdicts; if (-not $v) { $v = 'accept' }; @{ verdict = $v; reviewer = 'codex'; log = 'l'; findings = $(if ($v -ne 'accept') { 'F' }) } }
function Invoke-Claude { $global:fixes++; if ($global:fixes -ge 3) { $global:checks = ''; $global:prBase = $(if ($default) { $default } else { 'master' }) } }   # the third fix makes failing checks pass
function New-SubIssue { $global:calls += 'sub-issue'; 7 }
function Get-LogTail { if ($global:ci) { $global:ci } else { 'F' } }
function Get-Prompt { 'p' }
# One letter per round of the visual gate: a accept, r reject, p park (unverified), m missing evidence, s stale.
function Get-Evidence {
    $global:collected++; $state, $global:visual = $global:visual; $global:state = $state
    @{ head = 'abc'; items = @(@{ n = 1; ref = 'shot.png'; kind = 'visual'; criterion = 'button'; sha256 = $(if ($global:sha) { $global:sha } else { 'f00' }); files = @('1.png') }, @{ n = 2; ref = 'check:speed'; kind = 'timing'; criterion = 'speed' })
       park = $(if ($state -eq 'm') { 'missing' }); reject = $(if ($state -eq 's') { 'stale' }) }
}
function Get-VisualReview($items) {
    $global:final = "$args" -match 'Final: True'
    $global:reviews++; $global:passed = $items[1].passed
    @{ park = $(if ($global:state -eq 'p') { 'unverified' }); findings = $(if ($global:state -eq 'r') { 'codex rejects: clipped' })
       results = @(@{ name = 'codex'; model = 'gpt-x'; verdict = 'accept'; seen = 'SEEN 1: 1.png fine' }, @{ name = 'agy'; model = 'gemini'; verdict = 'unavailable'; why = 'out of usage' }) }
}
function Loop([string[]]$verdicts = 'accept', [string]$failing = '', [string[]]$visual = @(), [string]$prBase = 'master') {
    $global:calls = @(); $global:fixes = 0; $global:verdicts = $verdicts; $global:checks = $failing
    $global:visual = $visual; $global:collected = 0; $global:reviews = 0; $global:codes = @(); $global:dirty = @(); $global:ci = ''; $global:sha = ''; $global:ghFail = ''; $global:mergeCode = 0; $global:prBase = $prBase
    if ($visual) { Remove-Item "$base-triage.log" -ErrorAction SilentlyContinue }
    else { Set-Content "$base-triage.log" 'EVIDENCE: none' }
    Invoke-PrLoop 1 5 @{ review = $true } 'sonnet' 'text' $base
}
function Merges { @($global:calls -match '^pr merge').Count }

Check 'loop: accept returns no reason' (Loop) ''
Check 'loop: accept merges once' (Merges) 1
Check 'loop: major then accept merges' "$(Loop 'major', 'accept')|$(Merges)" '|1'
Check 'loop: major opens a sub-issue and calls the fixer' "$(@($global:calls -eq 'sub-issue').Count)|$global:fixes" '1|1'
Check 'loop: every review is the next round of the ladder' "$(Loop 'major', 'major', 'major')|$global:ladder|$global:fixes|$(Merges)" '|4|3|1'
Check 'loop: major never parks, fixes go on past round 6 until accepted' "$(Loop 'major', 'major', 'major', 'major', 'major', 'major', 'major')|$global:ladder|$global:fixes|$(Merges)" '|8|7|1'

Check 'loop: minor is fixed once without a new review' "$(Loop 'minor', 'never')|$global:fixes|$(Merges)|$($global:verdicts)" '|1|1|never'
Check 'loop: failing checks never park, fixes go on until they pass' "$(Loop -failing 'boom')|$global:fixes|$(Merges)" '|3|1'
Check 'loop: a PR with another base goes to the fixer until it is retargeted' "$(Loop -prBase 'dev')|$global:fixes|$(Merges)" '|3|1'
$global:heads = 'a', 'b', 'b', 'b'
Check 'loop: a push after the review is checked again, then merged by its sha' "$(Loop 'accept', 'accept', 'never')|$global:fixes|$(@($global:calls -match '^pr merge .*--match-head-commit b$').Count)|$($global:verdicts)" '|0|1|never'

# --- the visual gate in the loop ---
$null = Loop
Check 'gate: nothing visual means no collecting and no reviewer' "$global:collected|$global:reviews|$(Merges)" '0|0|1'
Check 'gate: accept merges once and says who' "$(Loop -visual 'a')|$(Merges)|$(@($global:calls -match 'issue close 1 .*accepted by codex \(gpt-x\)').Count)" '|1|1'
Check 'gate: a test named in the CI run log counts as passed' $global:passed $true
$summary = Get-Content -Raw "$base-visual1.md"
Check 'gate: summary on the PR and in the logs' "$(@($global:calls -match '^pr comment 5 --body-file').Count)|$($summary -match 'shot.png.*f00')|$($summary -match 'codex\*\* \(gpt-x\)')|$($summary -match 'out of usage')|$($summary -match 'Owner checks')" '1|True|True|True|True'
Check 'gate: reject, fix, new collection and review, merge' "$(Loop -visual 'r', 'a')|$global:fixes|$global:collected|$global:reviews|$(Merges)" '|1|2|2|1'
Check 'gate: a rejection opens and closes a sub-issue' "$(@($global:calls -eq 'sub-issue').Count)|$(@($global:calls -match '^issue close 7').Count)" '1|1'
Check 'gate: a fourth rejection goes to the final reviewer, fixes go on until it accepts' "$(Loop -visual 'r', 'r', 'r', 'r', 'r', 'a')|$global:final|$global:fixes|$(Merges)" '|True|4|1'
Check 'gate: unverified goes to the final reviewer without a fix' "$(Loop -visual 'p', 'a')|$global:final|$global:fixes|$(Merges)" '|True|0|1'
Check 'gate: evidence still missing for the final reviewer goes to the fixer' "$(Loop -visual 'm', 'm')|$global:reviews|$global:fixes|$(Merges)" '|1|1|1'
Check 'gate: stale evidence goes to the fixer, not a reviewer' "$(Loop -visual 's', 'a')|$global:reviews|$global:fixes|$(Merges)" '|1|1|1'
Check 'gate: after minor code findings the final head is judged' "$(Loop 'minor' -visual 'a')|$global:collected|$(Merges)" '|1|1'
# --- the merge gate: a command, not a loop; every refusal asserts that nothing merged ---
function Gate([string[]]$visual = @(), [string]$verdict = '', [string]$digest = '', [switch]$Merge) { $global:calls = @(); $global:visual = $visual; Invoke-MergeGate 1 5 $base $verdict $digest -Merge:$Merge }
function Word($g) { "$($g.word)|$(Merges)" }
function Fresh { $null = Loop; Set-Content "$base-triage.log" 'EVIDENCE: none' }
Fresh
Check 'merge gate: no evidence needed, merges by head sha' (Word (Gate -Merge)) 'merged|1'
Check 'merge gate: it merged the head it read' (@($global:calls -match '^pr merge 5 --squash --delete-branch --match-head-commit abc$').Count) 1
Check 'merge gate: the owner is not asked' "$(Word (Gate -Merge))|$(@($global:calls -match '^issue edit|^issue comment').Count)" 'merged|1|0'
Fresh; $global:prBase = 'dev'; $g = Gate -Merge
Check 'merge gate: a PR with another base refuses, and says how to retarget' "$(Word $g)|$($g.text -match 'gh pr edit 5 --base master')" 'failed|0|True'
Fresh; $default = $global:prBase = 'dev'
Check 'merge gate: a PR against dev merges where work lands on dev' (Word (Gate -Merge)) 'merged|1'
Fresh; $global:prBase = 'master'
Check 'merge gate: where work lands on dev, a PR against the default branch refuses' (Word (Gate -Merge)) 'failed|0'
$default = 'master'
Fresh; $g = Gate
Check 'merge gate: no -Merge only passes, and prints the head' "$(Word $g)|$($g.text -match 'HEAD: abc')" 'passed|0|True'
Fresh; $global:checks = 'boom'
Check 'merge gate: failing checks refuse' (Word (Gate -Merge)) 'failed|0'
Fresh; $global:codes = 1; $global:ci = 'x failed'
Check 'merge gate: failing CI refuses' (Word (Gate -Merge)) 'failed|0'
Fresh; $global:codes = -1
Check 'merge gate: CI that does not finish times out' (Word (Gate -Merge)) 'timeout|0'
Fresh; $global:codes = 1; $global:ci = 'no checks reported'
Check 'merge gate: a repo with no CI merges' (Word (Gate -Merge)) 'merged|1'
Fresh; $global:dirty = 'dirty'
Check 'merge gate: a tree that is not the head refuses' (Word (Gate -Merge)) 'failed|0'
foreach ($f in '--json body') { Fresh; $global:ghFail = $f; Check "merge gate: gh failing on '$f' refuses" (Word (Gate -Merge)) 'failed|0' }
Fresh; $global:mergeCode = 1
Check 'merge gate: GitHub refusing the merge is reported' (Word (Gate -Merge)) 'failed|1'

# evidence required: no triage answer counts as required
function Fresh2 { Fresh; Remove-Item "$base-triage.log" }
foreach ($c in @('stale', 's'), @('missing', 'm')) { Fresh2; Check "merge gate: $($c[0]) evidence refuses" (Word (Gate $c[1] -Merge)) 'evidence|0' }
Fresh2; $global:ghFail = '^run view'
Check 'merge gate: a check: test that CI does not report as passed refuses' (Word (Gate 'a' -Merge)) 'evidence|0'
Fresh2; $global:heads = 'zzz'
Check 'merge gate: evidence of another head than the PR head refuses' (Word (Gate 'a' -Merge)) 'failed|0'
Fresh2; $g = Gate 'a'; $d = [regex]::Match($g.text, 'DIGEST: (\w{64})').Groups[1].Value
Check 'merge gate: review run prints digest, evidence folder and items' "$($g.word)|$($d.Length)|$($g.text -match 'EVIDENCE: ')|$($g.text -match '1\. shot\.png.*1\.png')" 'passed|64|True|True'
$ok = "SEEN 1: 1.png ok`nSEEN 2: the test asserts it`nPROVES 2: yes`nVERDICT: ACCEPTED"; $vf = "$base-verdict.txt"
function Verdict([string]$text) { Set-Content $vf $text }
Verdict $ok
Check 'merge gate: the reviewed evidence and an accepted verdict merge' (Word (Gate 'a' $vf $d -Merge)) 'merged|1'
Verdict ($ok -replace 'ACCEPTED', 'accept')
Check 'merge gate: the legacy verdict word merges too' (Word (Gate 'a' $vf $d -Merge)) 'merged|1'
Check 'merge gate: a wrong digest refuses' (Word (Gate 'a' $vf 'x' -Merge)) 'evidence|0'
$global:sha = 'bad'
Check 'merge gate: evidence that changed since the review refuses' (Word (Gate 'a' $vf $d -Merge)) 'evidence|0'
$global:sha = ''; Remove-Item $vf
Check 'merge gate: no verdict file refuses, whatever an earlier run left' (Word (Gate 'a' '' $d -Merge)) 'evidence|0'
foreach ($c in @('NEED CHANGES', ($ok -replace 'ACCEPTED', 'NEED CHANGES')), @('no SEEN', "SEEN 2: the test`nPROVES 2: yes`nVERDICT: ACCEPTED"), @('no PROVES', "SEEN 1: 1.png ok`nSEEN 2: the test`nVERDICT: ACCEPTED")) {
    Verdict $c[1]; Check "merge gate: verdict '$($c[0])' refuses" (Word (Gate 'a' $vf $d -Merge)) 'evidence|0'
}
Remove-Item "$base-*"

# --- evidence.ps1 ---
. (Join-Path $scripts 'evidence.ps1')
$fixtures = Join-Path $PSScriptRoot 'fixtures'
$log = Join-Path $env:TEMP "wf-triage-$PID.log"
Set-Content $log "reason`nSIZE: small`nEVIDENCE: none"
Check 'required: triage none' (Test-VisualRequired $log '') $false
Check 'required: PR lists evidence' (Test-VisualRequired $log "## Evidence`n- a.png | x | visual") $true
Check 'required: PR says None' (Test-VisualRequired $log "## Evidence`n`nNone`n") $false
Set-Content $log 'EVIDENCE: visual'
Check 'required: triage visual, also for a small issue' (Test-VisualRequired $log "## Evidence`nNone") $true
Remove-Item $log
Check 'required: no triage answer counts as required' (Test-VisualRequired $log '') $true
$m = Get-Manifest "## Evidence`r`n<!-- - <ref> | x | visual -->`r`nHead: ``abc1234```r`n- ``a.mp4`` | jumps | Visual | 0.4-0.9, 2-2.5`r`n- check:t | speed | timing`r`n## Decisions`r`n- no"
Check 'manifest: head, items, comments and later sections ignored' "$($m.head)|$($m.items.Count)|$($m.items[0].ref)|$($m.items[0].kind)|$($m.items[0].windows)|$($m.items[1].n)" 'abc1234|2|a.mp4|visual|0.4-0.9, 2-2.5|2'

Check 'the PR template alone lists no evidence' (Get-Manifest (Get-Content -Raw (Join-Path $PSScriptRoot '../templates/github/pull_request_template.md'))).items.Count 0

$t = @(Get-FrameTimes 1.2 '')
function FrameError([double]$d, [string]$w) { try { $null = Get-FrameTimes $d $w; $false } catch { $true } }
Check 'frames: a 1.2 s clip gives 6 times inside it' "$($t.Count)|$($t[0] -ge 0)|$($t[-1] -lt 1.2)" '6|True|True'
$t = @(Get-FrameTimes 60 '10-11, 20-30')
Check 'frames: only from the windows, 3 to 8 each' "$($t.Count)|$($t[0])|$($t[-1])" '13|10|30'
Check 'frames: long clip needs windows' (FrameError 60 '') $true
Check 'frames: window past the end' (FrameError 5 '4-9') $true
Check 'frames: a 40 ms clip gives one frame at 0' "$(Get-FrameTimes 0.04 '')" '0'
Check 'frames: a window in the last 50 ms has no frame' (FrameError 2.5 '2.48-2.5') $true
$t = @(Get-FrameTimes 2.5 '2.4-2.5')
Check 'frames: a window at the end stays inside it' "$($t[0])|$($t[-1])" '2.4|2.45'
Check 'frames: more than 24' (FrameError 60 '1-3,5-7,9-11,13-15') $true

Check 'check: an empty name proves nothing' (Test-CheckPassed '' 'ok   other') $false
Check 'check: passing line' (Test-CheckPassed 'jump height' "ok   jump height`n") $true
Check 'check: CI log line of a failing-case test' (Test-CheckPassed 'fails on error' "test`tRun`t2026-01-01T10:00:00Z PASS fails on error") $true
Check 'check: absent' (Test-CheckPassed 'jump height' 'ok   other') $false
Check 'check: name without a result' (Test-CheckPassed 'jump height' 'collected jump height') $false
Check 'check: not passed' (Test-CheckPassed 'jump speed' 'jump speed: not passed') $false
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
Check 'collect: 6 frames named by millisecond' "$($e.items[2].files.Count)|$($e.items[2].files[0])|$(Test-Path "$tmp\ev1\$($e.items[2].files[5])")" '6|3-t0ms.png|True'
Check 'collect: none listed parks' ([bool](Collect 'None').park) $true
foreach ($c in @('absent', '- .evidence/issue-1/no.png | a | visual'), @('empty', '- .evidence/issue-1/empty.png | a | visual'),
        @('not added by the PR', '- ../origin.git/HEAD | a | visual'), @('failed download', '- https://github.com/o/r/releases/download/gone/r.png | a | visual')) {
    Check "collect: $($c[0]) parks" ((Collect $c[1]).park -match 'missing') $true
}
Check 'collect: a commit of only the evidence file keeps it current' (Collect '- shot.png | a | visual' (Git2 rev-parse HEAD~1)).reject ''
Check 'collect: any other commit after Head makes it stale' ((Collect '- .evidence/issue-1/clip.mp4 | a | visual' (Git2 rev-parse HEAD~1)).reject -match 'Stale') $true
Check 'collect: a test is not visual evidence' ((Collect '- check:layout | a | visual').reject -match 'image or video') $true
Check 'collect: a file is not audio or timing evidence, the fixer gets it' "$((Collect '- .evidence/issue-1/events.csv | a | timing').reject -match 'check:')|$((Collect '- shot.png | a | audio').park)" 'True|'
Check 'collect: no kind is a manifest error' ((Collect '- shot.png | a').reject -match 'kind') $true

New-Item -ItemType Directory "$tmp\logs" | Out-Null
try { throw 'interrupted' } catch { } finally { Save-Evidence $Repo "$tmp\logs" }
Check 'captures are copied out of the worktree' (Test-Path "$tmp\logs\worktree-evidence-*\issue-1\clip.mp4") $true
Pop-Location
if (-not $realFfmpeg) { Remove-Item function:ffmpeg, function:ffprobe }
$ErrorActionPreference = $prev

# --- visual reviewers, with fake codex, agy and claude ---
. (Join-Path $scripts 'lib.ps1'); . (Join-Path $scripts 'review.ps1')
$root = Split-Path $PSScriptRoot -Parent; $TimeoutMin = 1
function Say { }
$still = @{ n = 1; ref = 'a.png'; kind = 'visual'; criterion = 'button'; files = '1.png' }
$clip = @{ n = 2; ref = 'b.mp4'; kind = 'visual'; criterion = 'jump'; files = '2-t0ms.png', '2-t500ms.png' }
$good = "SEEN 1: 1.png a button`nSEEN 2: 2-t0ms.png on the ground`nSEEN 2: 2-t500ms.png in the air`nVERDICT: accept"
$quota = 'error: Individual quota reached.'
function Fake([string]$name, [string]$prompt, [string]$log) { $global:asked[$name] = $prompt; Set-Content $log "echoed prompt`n$($global:says[$name])"; if ($global:says[$name] -ne $quota) { Set-Content "$log.answer" $global:says[$name] } }
function Invoke-Reader($tool, $prompt, $log, $doing, $EvidenceDir, $Images) { $global:images[$tool] = $Images -join ' '; Fake $tool $prompt $log }
function Invoke-Claude($prompt, $log, $model, $Step, [switch]$ProjectTools, $ViewDir) { $global:view = $ViewDir; Fake 'claude' $prompt $log }
function Review($says, $items = @($still, $clip), $installed = @('codex', 'agy', 'claude')) {
    $global:says = $says; $global:asked = @{}; $global:images = @{}; $global:view = ''
    $script:round++
    Get-VisualReview $items "$tmp\ev" 'issue text' "$tmp\r$script:round" $installed
}
function Ran { ($global:asked.Keys | Sort-Object) -join ',' }
function Outcome($v) { if ($v.findings) { 'reject' } elseif ($v.park) { 'park' } else { 'accept' } }

Check 'both reviewers accept' "$(Outcome (Review @{ codex = $good; agy = $good }))|$(Ran)" 'accept|agy,codex'
Check 'frames are attached, not the clip' $global:images['codex'] '1.png 2-t0ms.png 2-t500ms.png'
$v = Review @{ agy = $good } -installed 'agy', 'claude'
Check 'codex missing: agy alone, with the reason' "$(Outcome $v)|$(Ran)|$($v.results[0].why)" 'accept|agy|not installed'
$v = Review @{ codex = $good; agy = $quota }
Check 'agy out of usage: codex alone, with the reason' "$(Outcome $v)|$(Ran)|$($v.results[1].why)" 'accept|agy,codex|out of usage'
$v = Review @{ codex = $quota; agy = $quota; claude = $good }
Check 'neither available: claude, read-only on the evidence folder' "$(Outcome $v)|$(Ran)|$global:view" "accept|agy,claude,codex|$tmp\ev"
Check 'conflict: the rejection wins' (Outcome (Review @{ codex = $good; agy = 'VERDICT: reject' })) 'reject'
Check 'findings are the answer, not the prompt codex echoes' ((Review @{ codex = "clipped`nVERDICT: reject"; agy = $quota }).findings -match 'echoed') $false
Check 'a rejection without observations stays one, no fallback' "$(Outcome (Review @{ codex = 'VERDICT: reject'; agy = $quota }))|$(Ran)" 'reject|agy,codex'
Check 'accept without every observation parks' (Outcome (Review @{ codex = "SEEN 1: 1.png ok`nVERDICT: accept"; agy = $good })) 'park'
Check 'accept without every frame of a clip parks' (Outcome (Review @{ codex = ($good -replace 'SEEN 2: 2-t500ms.*\n'); agy = $good })) 'park'
Check 'a text-only summary parks' (Outcome (Review @{ codex = "SEEN 1: the PR says so`nSEEN 2: done`nVERDICT: accept"; agy = $good })) 'park'
Check 'a failed reviewer parks, whatever the other says' (Outcome (Review @{ codex = 'crash'; agy = $good })) 'park'
Check 'unverified parks, with what the reviewer said' ((Review @{ codex = "item 2 never leaves the ground`nVERDICT: unverified"; agy = $good }).park -match 'never leaves the ground') $true
$null = Review @{ codex = "$good`nSECRET-CODEX"; agy = $good }
Check 'no prompt holds another reviewer''s answer' ($global:asked['agy'] -match 'SECRET-CODEX') $false

$sound = @{ n = 1; ref = 'c.wav'; kind = 'audio'; criterion = 'click sound'; files = '1.wav' }
$v = Review @{} -items @($sound)
Check 'audio from a recording parks, naming it' "$($v.park -match 'click sound')|$(Ran)" 'True|'
Check 'no reviewer at all parks' (Outcome (Review @{} -installed @('none'))) 'park'
$test = @{ n = 1; ref = 'check:jump speed'; kind = 'timing'; criterion = 'speed'; passed = $true }
Check 'a passed test the reviewer confirms' (Outcome (Review @{ codex = "SEEN 1: tests.py asserts it`nPROVES 1: yes`nVERDICT: accept"; agy = $quota } -items @($test))) 'accept'
Check 'a test that does not assert the property parks' (Outcome (Review @{ codex = "SEEN 1: tests.py`nPROVES 1: no`nVERDICT: accept"; agy = $quota } -items @($test))) 'park'
$test.passed = $false
Check 'a test that did not pass parks without a reviewer' "$(Outcome (Review @{} -items @($test)))|$(Ran)" 'park|'

# the real commands
. (Join-Path $scripts 'review.ps1')
$global:cmds = @()
function Invoke-Agent($CommandLine, $Prompt, $Log, $TimeoutSec, $WorkDir) { $global:cmds += "$WorkDir> $CommandLine"; Set-Content $Log $quota; 0 }
$null = Invoke-Reader codex 'p' "$tmp\cmd.log" 'X' "$tmp\ev" '1.png', '2.png'
$null = Invoke-Reader agy 'p' "$tmp\cmd.log" 'X' "$tmp\ev" '1.png'
Check 'codex: read-only, images attached, run from the evidence folder' ($global:cmds[0] -like "$tmp\ev> codex exec -o `"$tmp\cmd.log.answer`" -C `"$Repo`" --sandbox read-only -i 1.png -i 2.png -") $true
$added = $global:cmds[1].EndsWith('--add-dir "' + "$tmp\ev" + '"')
Check 'agy: sees the evidence folder, and never swaps Gemini for Claude' "$($global:cmds.Count)|$added" '2|True'
$null = Invoke-Reader codex 'p' "$tmp\cmd.log" 'X' "$tmp\ev" '1.png' -Model 'gpt-6.2-sol low'
Check 'codex: an image review runs on the ladder rung given' ($global:cmds[2] -like '*codex exec -m gpt-6.2-sol -c model_reasoning_effort=low -o *') $true
$ast = [Management.Automation.Language.Parser]::ParseFile((Join-Path $scripts 'lib.ps1'), [ref]$null, [ref]$null)
Invoke-Expression $ast.Find({ $args[0].Name -eq 'Invoke-Claude' }, $true).Extent.Text
$MaxRetries = 0; $global:cmds = @(); $quota = 'fine'
Invoke-Claude 'p' "$tmp\cmd2.log" 'opus' 'X' -ViewDir "$tmp\ev" -Effort xhigh | Out-Null
Check 'claude: the effort is passed on' ($global:cmds[0] -match ' --model opus --effort xhigh') $true
Check 'claude: read-only tools and the evidence folder' ($global:cmds[0] -like "*--tools Read,Grep,Glob*--add-dir `"$tmp\ev`"*") $true
Check 'claude: no write or shell tool' ($global:cmds[0] -match 'Bash|Edit|Write') $false
function Invoke-Agent($CommandLine, $Prompt, $Log) { $global:cmds += $CommandLine; Set-Content $Log 'ok'; [int]($CommandLine -match 'fable') }
$global:cmds = @(); Invoke-Claude 'p' "$tmp\cmd3.log" 'fable' 'X' | Out-Null
Check 'fable that fails goes to opus at once' "$($global:cmds.Count)|$($global:cmds[1] -match '--model opus$')" '2|True'

# --- only a finished answer counts: the real Invoke-Reader, with fake processes that echo an acceptance ---
. (Join-Path $scripts 'review.ps1')
function codex { }; function agy { }; function claude { }
function Invoke-Agent($CommandLine, $Prompt, $Log) {
    Set-Content $Log "user`n$good"   # codex echoes the prompt; agy and claude may quote it
    if ($CommandLine -match '^codex exec.* -o "([^"]+)"' -and $global:answer) { Set-Content $Matches[1] $global:answer }
    if ($CommandLine -match '^agy ') { $global:runs++ }
    if ($CommandLine -match '^agy ' -and $global:agy) { [IO.File]::AppendAllText($Log, "$([ordered]@{ conversation_id = 'c'; status = $global:status; response = $global:agy } | ConvertTo-Json -Compress)`n") }
    $global:exit
}
function Invoke-Claude($prompt, $log) { Set-Content $log $good; -1 }
function Ask { $script:round++; Get-Verdict 'p' "$tmp\v$script:round" 'X', 'Y' }
function Look { $script:round++; Get-VisualReview @($still, $clip) "$tmp\ev" 't' "$tmp\v$script:round" @('codex', 'agy', 'claude') }
$global:exit = 1; $global:answer = ''; $global:agy = ''; $global:status = 'SUCCESS'
Set-Content "$tmp\crash.log" "user`n$good`nERROR: stream disconnected"
Check 'crash after an echoed acceptance: no visual acceptance' (Get-VisualVerdict "$tmp\crash.log" @($still, $clip)) 'failed'
Check 'crash after an echoed acceptance: no review verdict from any reviewer' (Ask).verdict ''
$v = Look
Check 'crash after an echoed acceptance: the visual gate parks, with no observations' "$(Outcome $v)|$(@($v.results.seen | Where-Object { $_ }).Count)" 'park|0'
$global:answer = $good
Check 'an answer file of a failed run is not a verdict' "$((Ask).verdict)|$(Outcome (Look))" '|park'
$global:exit = 0; $global:answer = 'VERDICT: major'
Check 'the verdict is the answer, not the echo' (Ask).verdict 'major'
$global:answer = ''
$v = Look
Check 'agy that ends without its own answer: an echoed acceptance does not count' "$((Ask).verdict)|$(Outcome $v)|$(@($v.results.seen | Where-Object { $_ }).Count)" '|park|0'
$global:agy = $good; $global:status = 'ERROR'
Check 'agy: a result that is not a success is no answer' (Ask).verdict ''
$global:status = 'SUCCESS'
Check 'codex that ends without an answer: agy''s finished one counts' "$((Ask).reviewer)" 'agy gemini-4-hydrogen-low'
$global:agy = "caf$([char]0xE9) `"x`"`nVERDICT: major"
$r = Ask
Check 'agy: the answer is its decoded response, not its log' "$($r.verdict)|$([IO.File]::ReadAllText("$($r.log).answer") -ceq $global:agy)" 'major|True'
$global:agy = 'I hit a rate limit in the code I looked at.'
Check 'a finished answer without a verdict is a failure, not a usage limit' (Look).results[1].verdict 'failed'
$global:agy = "the rate limit handling drops requests`nVERDICT: major"; $global:runs = 0
Check 'agy: a finished rejection naming a limit is not asked again' "$((Ask).verdict)|$global:runs" 'major|1'
$global:agy = 'quota reached'; $global:status = 'ERROR'; $global:runs = 0; $null = Ask
Check 'agy: on the ladder, Gemini out of quota passes to agy''s Claude' $global:runs 2
$global:status = 'SUCCESS'
$global:agy = "BRIEF-START`nfacts`nBRIEF-END"
Check 'the brief is read from agy''s answer' (Get-Brief 1 't' "$tmp\b") 'facts'

# --- the review ladder ---
$global:exit = 0; $global:status = 'SUCCESS'; $global:answer = $good; $global:agy = "it breaks`nVERDICT: major"; $global:cmds = @()
function Invoke-Agent($CommandLine, $Prompt, $Log) { $global:cmds += $CommandLine; Set-Content $Log 'x'; if ($CommandLine -match '^codex exec.* -o "([^"]+)"') { Set-Content $Matches[1] $global:answer }
    if ($CommandLine -match '^agy ') { [IO.File]::AppendAllText($Log, "$([ordered]@{ conversation_id = 'c'; status = $global:status; response = $global:agy } | ConvertTo-Json -Compress)`n") }; $global:exit }
function Invoke-Claude($prompt, $log, $model, $Step, $ViewDir, $Effort) { $global:effort += "$model $Effort|"; Set-Content $log $global:says['claude']; 0 }
$global:effort = ''; $global:says = @{ claude = 'VERDICT: accept' }; $script:round++; $r = Get-Verdict 'p' "$tmp\v$script:round" 'X', 'Y' -Round 6
Check 'ladder: both review with the round''s models' "$($global:cmds[0] -match '-m gpt-6.1-terra -c model_reasoning_effort=high ')|$($global:cmds[1] -match '--model gemini-4-neon-high ')|$global:effort" 'True|True|'
Check 'ladder: the stricter verdict wins, with the findings of who did not accept' "$($r.verdict)|$($r.reviewer)|$($r.findings -match '^agy gemini-4-neon-high:\s+it breaks')|$($r.findings -match 'codex')" 'major|codex gpt-6.1-terra high and agy gemini-4-neon-high|True|False'
$global:exit = 1; $script:round++; $r = Get-Verdict 'p' "$tmp\v$script:round" 'X', 'Y' -Round 2
Check 'ladder: neither answers, so claude reviews with the round''s model' "$($r.verdict)|$($r.reviewer)|$global:effort" 'accept|claude haiku medium|haiku medium|'
$global:exit = 0; $global:effort = ''; $global:cmds = @(); $script:round++; $r = Get-Verdict 'p' "$tmp\v$script:round" 'X', 'Y' -Round 13
Check 'ladder: round 13 is the final verdict, claude alone' "$($r.reviewer)|$global:effort|$($global:cmds.Count)" 'claude fable medium|fable medium||0'
$global:effort = ''; $script:round++; $r = Get-Verdict 'p' "$tmp\v$script:round" 'X', 'Y' -Round 20
Check 'ladder: past round 13 the final verdict repeats' "$($r.reviewer)|$global:effort" 'claude fable medium|fable medium|'

# --- the final judge of the evidence: opus at xhigh effort, alone ---
function Invoke-Claude($prompt, $log, $model, $Step, $ViewDir, $Effort) { $global:effort += "$Effort|"; Set-Content $log $global:says['claude']; 0 }
$global:effort = ''; $global:says = @{ claude = "item 2 never leaves the ground`nVERDICT: unverified" }
$v = Get-VisualReview @($still, $clip) "$tmp\ev" 't' "$tmp\vfinal2" -Final -installed @('claude')
Check 'final evidence review: what opus cannot verify goes to the fixer, no park' "$(Outcome $v)|$($v.findings -match 'never leaves the ground')|$global:effort" 'reject|True|xhigh|'

# --- agent chain: real lib and review, a scripted Invoke-Agent. Rules answer in order; one with n answers n times. ---
. (Join-Path $scripts 'lib.ps1'); . (Join-Path $scripts 'review.ps1')
$q = 'You have hit your usage limit.'; $MaxRetries = 0; $RetryWaitMin = 1; $TimeoutMin = 1
function Rule($match, $say = '', $answer = $null, $code = 0, $n = $null) { @{ match = $match; say = $say; answer = $answer; code = $code; n = $n; used = 0 } }
function Behave([object[]]$rules) { $global:rules = $rules; $global:cmds = @(); $global:sleeps = 0 }
function Start-Sleep { $global:sleeps++ }
function Invoke-Agent($CommandLine, $Prompt, $Log) {
    $global:cmds += $CommandLine; $script:mx = @{ id = "m$($global:cmds.Count)" }   # so that the callers' verdicts are spooled
    $r = $global:rules | Where-Object { $CommandLine -match $_.match -and ($null -eq $_.n -or $_.used -lt $_.n) } | Select-Object -First 1
    if (-not $r) { Add-Content $Log 'no rule'; return 1 }
    $r.used++; Add-Content $Log $r.say
    if ($CommandLine -match '^agy .*Read the file (\S+)') { $global:seen = [IO.File]::ReadAllText((Join-Path $Repo $Matches[1])) }
    if ($null -ne $r.answer) {
        if ($CommandLine -match '^codex exec.* -o "([^"]+)"') { Set-Content $Matches[1] $r.answer }
        elseif ($CommandLine -match '^agy ') { Add-Content $Log (ConvertTo-Json ([ordered]@{ conversation_id = 'c'; status = 'SUCCESS'; response = $r.answer }) -Compress) }
    }
    [int]$r.code
}
$cl = "$tmp\cl.log"
Behave @((Rule 'claude' $q))
$thrown = try { $null = Invoke-Claude 'p' $cl 'opus' 'X'; '' } catch { "$_" }
Check 'claude: no retries left, so no wait, and it throws' "$($thrown -match '^Claude still failing')|$global:sleeps|$($global:cmds.Count)" 'True|0|1'
Behave @((Rule 'claude' $q)); $MaxRetries = 1; Remove-Item $cl
$null = try { Invoke-Claude 'p' $cl 'opus' 'X' } catch { }
Check 'claude: one retry is two runs and one wait' "$($global:cmds.Count)|$global:sleeps" '2|1'
$MaxRetries = 0; Remove-Item $cl, "$cl.fable" -ErrorAction SilentlyContinue
Behave @((Rule 'model fable' $q 0 0 1), (Rule 'model opus' 'ok'))
Check 'claude: fable at quota falls to opus' "$(Invoke-Claude 'p' $cl 'fable' 'X')|$((Get-Content $cl) -join '')|$((Get-Content "$cl.fable") -join '')" "0|ok|$q"

$rl = "$tmp\rd.log"
Behave @((Rule 'codex' '' 'A'))
$null = Invoke-Reader codex 'p' $rl 'X' -Model 'gpt-x'
$null = Invoke-Reader codex 'p' $rl 'X' -CodexProfile chat -Model 'gpt-y low'
Check 'codex: a model alone adds no effort' ($global:cmds[0] -like 'codex exec -m gpt-x -o *' -and $global:cmds[0] -notmatch ' -c ') $true
Check 'codex: a profile, a model and an effort' ($global:cmds[1] -like 'codex exec -p chat -m gpt-y -c model_reasoning_effort=low -o *') $true
Behave @((Rule '' 'x' 'A' -1))
Remove-Item "$rl*"; $c = Invoke-Reader codex 'p' $rl 'X'
Check 'codex: a timeout returns -1 and leaves no answer' "$c|$(Test-Path "$rl.answer")" '-1|False'
Remove-Item "$rl*"; $c = Invoke-Reader agy 'p' $rl 'X'
Check 'agy: a timeout returns -1 and leaves no answer' "$c|$(Test-Path "$rl.answer")" '-1|False'
Check 'a timeout leaves one verdict hashtable and a string brief' "$(@(Get-Verdict 'p' "$tmp\gv" 'X', 'Y').Count)|$((Get-Brief 1 't' "$tmp\gb").GetType().Name)" '1|String'
Behave @((Rule '^agy ' 'boom' $null 1), (Rule '^codex ' 'x' "BRIEF-START`nfacts`nBRIEF-END"))
Check 'brief: agy fails with no limit, codex answers' (Get-Brief 1 't' "$tmp\gc") 'facts'
Set-Content "$Repo\.runner-prompt.md" mine; $global:seen = ''
Behave @((Rule '^agy ' '' 'A')); $null = Invoke-Reader agy 'the prompt' $rl 'X'
$ok = "$global:seen|$((Get-Content "$Repo\.runner-prompt.md") -join '')|$(@(Get-ChildItem $Repo -Filter '.runner-prompt-*.md' -Force).Count)"
Behave @((Rule '^agy ' '' $null -1)); $null = Invoke-Reader agy 'the prompt' $rl 'X'
Check 'agy: its prompt file is its own, and removed after exit 0 and after a timeout' "$ok|$((Get-Content "$Repo\.runner-prompt.md") -join '')|$(@(Get-ChildItem $Repo -Filter '.runner-prompt-*.md' -Force).Count)" 'the prompt|mine|0|mine|0'
Remove-Item "$Repo\.runner-prompt.md"

$n = 0; function Chain([string[]]$rungs, $key = '', $retries = 0) { $script:n++; Invoke-Chain 'p' "$tmp\ch$script:n" $rungs $key $retries }
Behave @((Rule '^codex exec -p chat' '' 'ADVICE'), (Rule '^codex' $q $null 1), (Rule '^claude' 'C'))
$r = Chain 'codex gpt-6.2-sol low', 'chatgpt chat gpt-6-luna medium', 'claude opus'
Check 'chain: the chatgpt route is a codex profile, and claude does not run' "$($r.who)|$($global:cmds.Count)|$($global:cmds[1] -like 'codex exec -p chat -m gpt-6-luna -c model_reasoning_effort=medium -o *')" 'chatgpt chat gpt-6-luna medium|2|True'
Behave @((Rule '^codex' $q $null 1), (Rule '^claude' 'C'))
$r = Chain 'codex gpt-6.2-sol low', 'chatgpt chat gpt-6-luna medium', 'claude opus'
Check 'chain: every codex route at quota, claude answers, in order' "$($r.who)|$($global:cmds.Count)|$($global:cmds[0] -like 'codex exec -m*')|$($global:cmds[1] -like 'codex exec -p chat*')|$($global:cmds[2] -like 'claude *')" 'claude opus|3|True|True|True'
Behave @((Rule '^agy ' $q $null 1), (Rule '^codex' '' 'A'))
$r = Chain 'agy m1', 'agy m2', 'codex'
Check 'chain: agy rungs at quota go in the given order, each through agy''s Claude, then codex' "$($r.who)|$($global:cmds[0] -match '--model m1 ')|$($global:cmds[2] -match '--model m2 ')|$($global:cmds.Count)" 'codex|True|True|5'
Behave @((Rule '^codex' 'x' 'A' -1), (Rule '^claude' 'C'))
$r = Chain 'codex', 'claude opus'
Check 'chain: a timeout stops it at once, with a distinct result' "$($r.who)|$($global:cmds.Count)" 'timeout|1'
Behave @((Rule '' 'x' 'A'))
$bad = @(@('codex gpt&calc'), @('claude "x|y"'), @('agy'), @('foo bar'), @('claude opus', 'codex'), @('chatgpt'), @('codex a b c d'), @(''))
Check 'chain: a malformed rung throws before any process starts' "$(@($bad | Where-Object { try { $null = Chain $_; $false } catch { $true } }).Count)|$($global:cmds.Count)" "$($bad.Count)|0"
function Get-Command { if ($args[0] -ne 'agy') { Microsoft.PowerShell.Core\Get-Command @args } }   # agy is not installed
$r = Chain 'agy m', 'codex'
Check 'chain: a tool that is not installed is skipped' "$($r.who)|$($global:cmds.Count)" 'codex|1'
Remove-Item function:Get-Command
foreach ($v in 'NEED CHANGES', 'ACCEPTED') {
    Behave @((Rule '^codex' '' 'no verdict here'), (Rule '^claude' '' $null 0)); $global:rules[1].say = "fine`nVERDICT: $v"
    $r = Chain 'codex', 'claude opus' 'VERDICT'
    Check "chain: an answer without the key is passed over ($v)" "$($r.who)|$($r.text -match "VERDICT: $v")" 'claude opus|True'
}
Behave @((Rule '^agy ' '' 'I hit a rate limit in the code.'))
$r = Chain 'agy m' 'VERDICT' 1
Check 'chain: an answer without the key is no limit and no wait' "[$($r.who)]|$global:sleeps" '[]|0'
Behave @((Rule '^claude' "the rate limit logic is fine`nRESULT: done"))
$r = Chain 'claude opus' '' 1
Check 'chain: claude naming a limit in a finished answer is an answer' "$($r.who)|$global:sleeps" 'claude opus|0'
Behave @((Rule '^codex' $q $null 1), (Rule '^claude' $q))
$r = Chain 'codex', 'claude opus' '' 1
Check 'chain: all at quota waits once per retry and returns none, no throw' "[$($r.who)]|$global:sleeps" '[]|1'
$global:sleeps = 0; $r = Chain 'codex', 'claude opus' '' 0
Check 'chain: no retries, no wait' "[$($r.who)]|$global:sleeps" '[]|0'
Behave @((Rule '^codex' $q $null 1 1), (Rule '^codex' '' 'A'))
$r = Chain 'codex' '' 1
Check 'chain: quota on pass 1, an answer on pass 2' "$($r.who)|$global:sleeps" 'codex|1'
Behave @((Rule '^codex' 'segfault' $null 1))
$r = Chain 'codex' '' 2
Check 'chain: failures that are no limit do not wait' "[$($r.who)]|$global:sleeps" '[]|0'
Behave @((Rule 'model fable' $q 0), (Rule 'model opus' 'boom' $null 1)); Set-Content "$tmp\ch$($n + 1)-p0-1.log.answer" stale
$r = Chain 'claude fable medium'
Check 'chain: fable at quota then opus failing is no answer, a stale answer is ignored' "[$($r.who)]|$($global:cmds.Count)" '[]|2'
$spool = "$env:LOCALAPPDATA\ai-workflow\metrics-spool"
function Accepted([scriptblock]$call) { Remove-Item "$spool\*" -ErrorAction SilentlyContinue; $null = & $call; @(Get-ChildItem $spool -Filter *.accept.json | ForEach-Object { (Get-Content -Raw $_.FullName | ConvertFrom-Json).ok }) -join ',' }
$got = foreach ($a in 'no verdict here', 'VERDICT: accept') { Behave @((Rule '^codex' '' $a)); Accepted { Chain 'codex' 'VERDICT' }; Behave @((Rule '^codex' '' $a), (Rule '^agy ' '' $a), (Rule '^claude ')); Accepted { Get-Verdict 'p' "$tmp\acc$([guid]::NewGuid())" 'X', 'Y' -Round 1 } }
Check 'metrics: chain and review say whether the answer counted' ($got -join ' ') 'False False,False,False True True,True'
$got = foreach ($a in 'nothing', "BRIEF-START`nfacts`nBRIEF-END") { Behave @((Rule '^agy ' '' $a), (Rule '^codex' '' $a)); Accepted { Get-Brief 1 't' "$tmp\acc$([guid]::NewGuid())" } }
Check 'metrics: so does the investigation' ($got -join ' ') 'False,False True'
$got = foreach ($a in @(@('', $good, 0), @('', 'VERDICT: reject', 0), @('boom', $null, 1), @($q, $null, 0), @('', "SEEN 1: 1.png ok`nVERDICT: accept", 0))) { Behave @((Rule '^codex' $a[0] $a[1] $a[2])); Accepted { Get-VisualReview @($still, $clip) "$tmp\ev" 't' "$tmp\acc$([guid]::NewGuid())" -installed @('codex') } }
Check 'metrics: so does the visual review: accept and reject count; failed, unavailable and incomplete do not' ($got -join ' ') 'True True False False False'
Remove-Item function:Rule, function:Behave, function:Invoke-Agent, function:Start-Sleep, function:Accepted; Remove-Item $spool -Recurse -Force; $script:mx = $null

# --- agent.ps1 as a process, with fake agy, codex and claude on PATH ---
$bin = "$tmp\agentbin"; New-Item -ItemType Directory $bin -Force | Out-Null; $calls = "$bin\calls.log"
$quotaCmd = "echo error: Individual quota reached.`r`nexit /b 1"
Set-Content "$bin\agy.cmd" "@echo off`r`necho agy>> `"$calls`"`r`n$quotaCmd"
Set-Content "$bin\claude.cmd" "@echo off`r`necho claude>> `"$calls`"`r`nif exist `"$bin\claude-ok`" (echo C-OK& exit /b 0)`r`n$quotaCmd"
Set-Content "$bin\codex.cmd" "@echo off`r`necho codex %*>> `"$calls`"`r`nset chat=`r`nset out=`r`n:next`r`nif `"%~1`"==`"`" goto done`r`nif `"%~1`"==`"-p`" if `"%~2`"==`"chat`" set chat=1`r`nif `"%~1`"==`"-o`" set out=%~2`r`nshift`r`ngoto next`r`n:done`r`nif defined chat if defined out (echo ADVICE-OK> `"%out%`"& exit /b 0)`r`n$quotaCmd"
Set-Content "$bin\prompt.md" 'advise'
$oldPath = $env:PATH; $env:PATH = "$bin;$env:PATH"
function Agent([string]$rungs, $extra = @()) { Remove-Item $calls -ErrorAction SilentlyContinue; $global:out = @(powershell -NoProfile -File (Join-Path $scripts 'agent.ps1') -PromptFile "$bin\prompt.md" -Rungs $rungs -Repo $Repo -MaxRetries 0 @extra); $LASTEXITCODE }
$all = 'agy gemini-4-carbon-high;agy claude-opus-5-5-high;codex gpt-6.2-sol low;chatgpt chat gpt-6-luna medium;claude fable medium'
$code = Agent $all
Check 'agent.ps1: quota down the chain, the chatgpt profile answers' "$code|$($global:out -contains 'ADVICE-OK')|$($global:out[-1])|$(@(Get-Content $calls) -contains 'claude')" '0|True|AGENT: chatgpt chat gpt-6-luna medium|False'
Set-Content "$bin\codex.cmd" "@echo off`r`n$quotaCmd"; Set-Content "$bin\claude-ok" x
$code = Agent $all
Check 'agent.ps1: everything but claude at quota, claude answers' "$code|$($global:out -match 'C-OK' -join '')|$($global:out[-1])" '0|C-OK|AGENT: claude fable medium'
Remove-Item "$bin\claude-ok"
$code = Agent $all
Check 'agent.ps1: everything at quota is none, with no exception text' "$code|$($global:out[-1])|$(@($global:out -match 'Exception|At line').Count)" '1|AGENT: none|0'
Remove-Item $calls -ErrorAction SilentlyContinue; $prev = $ErrorActionPreference; $ErrorActionPreference = 'Continue'; $null = powershell -NoProfile -File (Join-Path $scripts 'agent.ps1') -PromptFile "$bin\prompt.md" -Repo $Repo 2>&1; $ErrorActionPreference = $prev
Check 'agent.ps1: without -Rungs it fails before any call' "$LASTEXITCODE|$(Test-Path $calls)" '1|False'
Set-Content "$bin\agy.cmd" "@echo off`r`necho agy>> `"$calls`"`r`nping -n 120 127.0.0.1 >nul"
$t0 = Get-Date; $code = Agent 'agy gemini-4-carbon-high;codex gpt-6.2-sol low' @('-TimeoutMin', '0.05')
Check 'agent.ps1: a timeout is AGENT: timeout, exit 2, quick, and nothing runs after it' "$code|$($global:out[-1])|$(((Get-Date) - $t0).TotalSeconds -lt 30)|$(@(Get-Content $calls) -join ',')" '2|AGENT: timeout|True|agy'
$env:PATH = $oldPath
Check 'agent.ps1: runs no gh or git' ((Get-Content -Raw (Join-Path $scripts 'agent.ps1')) -match '\b(gh|git)\s') $false
