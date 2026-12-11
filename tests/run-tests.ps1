# Offline self-check: .\tests\run-tests.ps1  (no GitHub, no agents needed)
$ErrorActionPreference = 'Stop'
$scripts = Join-Path (Split-Path $PSScriptRoot -Parent) 'scripts'
. (Join-Path $scripts 'lib.ps1')
$fail = 0
$ownerLa = $env:LOCALAPPDATA; $env:LOCALAPPDATA = Join-Path $env:TEMP "wf-la-$PID"; New-Item -ItemType Directory -Force $env:LOCALAPPDATA | Out-Null   # no test writes the owner's logs or metrics
try {
function Check([string]$name, $actual, $expected) {
    if ("$actual" -eq "$expected") { Write-Host "ok   $name" }
    else { Write-Host "FAIL ${name}: got '$actual', expected '$expected'"; $script:fail++ }
}

# --- Invoke-Claude refuses a model or effort the command line would misread (the throw comes before any agent starts) ---
foreach ($bad in @('opus&calc', 'opus|x', 'a b', 'x"y', '%PATH%')) { $r = try { Invoke-Claude 'p' "$env:TEMP\none.log" $bad; 'accepted' } catch { 'refused' }; Check "claude: model '$bad' is refused" $r 'refused' }
$r = try { Invoke-Claude 'p' "$env:TEMP\none.log" 'opus' @() -Effort 'high&x'; 'accepted' } catch { 'refused' }; Check 'claude: effort with a metacharacter is refused' $r 'refused'
foreach ($ok in 'opus', 'claude-sonnet-4-5', 'high', 'xhigh') { Check "claude: '$ok' passes the check" ("$ok" -match '[&|<>^%"\s]') $false }

# --- next-issue.ps1 against a fake gh ---
$global:issuesJson = ''
$global:milestonesJson = '[{"number":1,"title":"Later","due_on":"2027-02-01T00:00:00Z"},{"number":2,"title":"Sooner","due_on":"2027-01-01T00:00:00Z"}]'
function gh { if ("$args" -match 'issue list') { $global:issuesJson } else { $global:milestonesJson } }
function Next([string]$m = '') { & (Join-Path $scripts 'next-issue.ps1') -Repo $PSScriptRoot -Milestone $m }

$global:issuesJson = '[
 {"number":1,"body":"","labels":[],"milestone":{"number":1,"title":"Later"}},
 {"number":2,"body":"","labels":[{"name":"needs-human"},{"name":"wip"}],"milestone":{"number":2,"title":"Sooner"}},
 {"number":3,"body":"Depends on #2","labels":[],"milestone":{"number":2,"title":"Sooner"}},
 {"number":4,"body":"depends on #99","labels":[],"milestone":{"number":2,"title":"Sooner"}},
 {"number":5,"body":"","labels":[],"milestone":null}
]'
Check 'earliest milestone first, skips dependants of open issues' (Next) 2
Check 'milestone filter by title' (Next 'Later') 1
Check 'milestone filter by number' (Next '1') 1
Check 'milestone filter by leading code' (Next 'Lat') ''
Check 'milestone filter by title prefix word' (Next 'Sooner') 2
$global:issuesJson = '[{"number":7,"body":"","labels":[{"name":"blocked"},{"name":"epic"}],"milestone":null}]'
Check 'labels never block' (Next) 7
Check 'an excluded issue is not picked again' (& (Join-Path $scripts 'next-issue.ps1') -Repo $PSScriptRoot -Exclude 7) ''
$global:issuesJson = '[{"number":7,"body":"Blocked by #8","labels":[],"milestone":null},{"number":8,"body":"","labels":[],"milestone":null}]'
Check 'Blocked by #N waits for #N' (Next) 8
$global:issuesJson = '[{"number":7,"body":"Depends on #99","labels":[],"milestone":null}]'
Check 'Depends on a closed issue is ready' (Next) 7
$global:issuesJson = '[]'
Check 'no issues' (Next) ''
# issue-form field with several dependencies: the second one is still open
$global:issuesJson = '[
 {"number":20,"body":"### Depends on\n\n#99 #21\n","labels":[],"milestone":null},
 {"number":21,"body":"### Depends on\n\n_No response_\n","labels":[],"milestone":null}
]'
Check 'every listed dependency counts' (Next) 21

# milestone description gives order and dependencies (v1 format)
$global:milestonesJson = '[{"number":2,"title":"Sooner","due_on":"2027-01-01T00:00:00Z","description":"## Tasks\n1. #9 [X-2] Second by number, first by list (depends on: None)\n1. #8 [X-1] Needs nine (depends on: #9)\n1. #7 [X-0] Last"}]'
$global:issuesJson = '[
 {"number":7,"body":"","labels":[],"milestone":{"number":2,"title":"Sooner"}},
 {"number":8,"body":"","labels":[],"milestone":{"number":2,"title":"Sooner"}},
 {"number":9,"body":"","labels":[],"milestone":{"number":2,"title":"Sooner"}}
]'
Check 'task list order beats issue number' (Next) 9
$global:issuesJson = '[
 {"number":7,"body":"","labels":[],"milestone":{"number":2,"title":"Sooner"}},
 {"number":8,"body":"","labels":[],"milestone":{"number":2,"title":"Sooner"}},
 {"number":9,"body":"","labels":[],"milestone":{"number":2,"title":"Sooner"}}
]'
Check 'task waits for its listed dependency' (& (Join-Path $scripts 'next-issue.ps1') -Repo $PSScriptRoot -Exclude 9) 7
$global:milestonesJson = '[]'
$global:issuesJson = '[
 {"number":7,"body":"","labels":[{"name":"no-dependencies"}],"milestone":null},
 {"number":8,"body":"","labels":[],"milestone":null},
 {"number":9,"body":"","labels":[{"name":"no-dependencies"}],"milestone":null}
]'
function Beside([int[]]$r) { & (Join-Path $scripts 'next-issue.ps1') -Repo $PSScriptRoot -Exclude $r -Running $r }
Check 'beside a labeled issue only labeled ones start' (Beside 7) 9
Check 'beside an unlabeled issue nothing starts' (Beside 8) ''
Check 'with nothing running an unlabeled issue starts' (& (Join-Path $scripts 'next-issue.ps1') -Repo $PSScriptRoot -Exclude 7) 8
Remove-Item function:gh

# --- gates.ps1 ---
. (Join-Path $scripts 'gates.ps1')
$form = "### Type`n`nImplementation`n`n### Size`n`nStandard`n`n### Risk`n`nHigh`n`n### Acceptance criteria`n`n- [ ] It works`n"
Check 'form field: size' (Get-BodyField $form 'Size') 'Standard'
Check 'form field: missing' (Get-BodyField $form 'Budget') ''
Check 'form field: empty answer' (Get-BodyField "### Size`n`n_No response_`n" 'Size') ''
Check 'lint: checkbox criteria pass' (Test-HasCriteria $form) $true
Check 'lint: plain heading with text passes' (Test-HasCriteria "Acceptance criteria:`nThe page loads") $true
Check 'lint: no criteria fails' (Test-HasCriteria "Please make it better") $false
Check 'lint: empty criteria section fails' (Test-HasCriteria "### Acceptance criteria`n`n### Test command`n`nmake test") $false

# --- lib.ps1 ---
$log = Join-Path $env:TEMP "wf-test-$PID.log"
Set-Content $log "prompt echo`nVERDICT: reject`nfindings`n**VERDICT: Accept**`ntokens used"
Check 'last verdict wins' (Get-Result $log 'VERDICT') 'accept'
Check 'missing key' (Get-Result $log 'RESULT') ''
Check 'no limit' (Test-LimitHit $log) $false
Add-Content $log "You've hit your session limit - resets 3pm"
Check 'limit detected' (Test-LimitHit $log) $true
Set-Content $log 'error: Individual quota reached. Please upgrade your subscription to increase your limits. Resets in 13m8s.'
Check 'agy quota detected' (Test-LimitHit $log) $true
Set-Content $log "parks on a usage limit.`n`nRESULT: done"
Check 'finished agent naming a limit' (Test-LimitHit $log) $false

Remove-Item $log
Check 'stdin reaches the command, exit code returned' (Invoke-Agent 'findstr hello' "hello agent" $log 30 $env:TEMP) 0
Check 'output lands in the log' ((Get-Content -Raw $log).Trim()) 'hello agent'
Check 'failing command' (Invoke-Agent 'findstr nomatch' "hello" $log 30 $env:TEMP) 1
Check 'step line names the tool' ("$(Invoke-Agent 'codex-not-installed' '' $log 30 $env:TEMP 'REVIEWING' 6>&1)" -match 'CODEX IS REVIEWING\.\.\.') $true
$ev = Join-Path $env:TEMP "wf-ev-$PID"; New-Item -ItemType Directory "$ev\.git" -Force | Out-Null
Check 'event lines a tool writes are printed' ("$(Invoke-Agent '(if exist .git\runner-events.log echo meshy is making a 3d model: x>> .git\runner-events.log)' '' $log 30 $ev 6>&1)" -match 'MESHY IS MAKING A 3D MODEL: X') $true
Remove-Item "$ev\.git" -Recurse -Force; New-Item -ItemType Directory "$ev\real" | Out-Null; Set-Content "$ev\.git" "gitdir: $ev\real"   # a worktree: .git is a file
Check 'a worktree: event lines come from the folder .git names' ("$(Invoke-Agent '(if exist real\runner-events.log echo tripo done>> real\runner-events.log)' '' $log 30 $ev 6>&1)" -match 'TRIPO DONE') $true
Set-Content "$ev\.git" 'gitdir: gone'
Check 'a worktree whose git folder is missing still runs' (Invoke-Agent 'findstr hello' 'hello' $log 30 $ev) 0
Remove-Item $ev -Recurse -Force
Check 'timeout kills the process' (Invoke-Agent 'ping -n 60 127.0.0.1' '' $log 2 $env:TEMP) -1
Start-Sleep 1   # the killed process releases the log a moment later
Remove-Item $log
# the kill takes the whole tree: a grandchild that would write "late" after 9 s must not
$tk = Join-Path $env:TEMP "wf-tree-$PID"; New-Item -ItemType Directory $tk | Out-Null
function Child([int]$sleep) { Remove-Item "$tk\*" -ErrorAction SilentlyContinue; "powershell -NoProfile -EncodedCommand " + [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes("sc '$tk\started' 1; Start-Sleep $sleep; sc '$tk\late' 1")) }
Check 'tree kill control: a child that finishes in time leaves its late file' "$(Invoke-Agent (Child 1) '' $log 60 $env:TEMP)|$(Test-Path "$tk\late")" '0|True'
$t0 = Get-Date; $code = Invoke-Agent (Child 9) '' $log 1 $env:TEMP
while (((Get-Date) - $t0).TotalSeconds -lt 14) { Start-Sleep 1 }
Check 'timeout kills the grandchildren too' "$code|$(Test-Path "$tk\started")|$(Test-Path "$tk\late")" '-1|True|False'
Remove-Item $tk -Recurse -Force; Remove-Item $log -ErrorAction SilentlyContinue

# --- metrics: what Invoke-Agent spools for ai-analysis, with a fake record.py and a fake claude ---
$mt = Join-Path $env:TEMP "wf-metrics-$PID"; $spool = "$env:LOCALAPPDATA\ai-workflow\metrics-spool"; $rp = "$env:LOCALAPPDATA\ai-analysis\record.py"
New-Item -ItemType Directory -Force "$mt\bin", (Split-Path $rp) | Out-Null; $log = "$mt\step.log"; $oldPath = $env:PATH; $env:PATH = "$mt\bin;$env:PATH"
Set-Content "$mt\bin\claude.cmd" "@echo off`r`necho %*`r`nif exist `"%~dp0slow`" ping -n 60 127.0.0.1 >nul`r`nexit /b 3"
$fake = "import os, sys; open(r'$mt\calls.txt', 'a').write(' '.join(sys.argv[1:] + [os.getcwd()]) + '\n')"
function Step-Agent([string]$cmd = 'claude -p --model haiku', [int]$timeout = 30) { Remove-Item "$spool\*" -ErrorAction SilentlyContinue; $global:LASTEXITCODE = 7; $t0 = Get-Date; $code = Invoke-Agent $cmd '' $log $timeout $env:TEMP; $global:took = ((Get-Date) - $t0).TotalSeconds; "$code|$LASTEXITCODE" }
function Spooled([string]$ext) { $f = @(Get-ChildItem $spool -Filter "*$ext" -ErrorAction SilentlyContinue); if ($f.Count -eq 1) { Get-Content -Raw $f[0].FullName } }
Check 'metrics: without a recorder the command is unchanged and nothing is spooled' "$(Step-Agent)|$((Get-Content $log) -match 'session-id')|$(Test-Path $spool)" '3|7|False|False'
Set-Content $rp $fake; Set-Content $log 'old'
$r = Step-Agent; $end = Spooled '.end.json' | ConvertFrom-Json; $out = Spooled '.log'; Remove-Item $log
Check 'metrics: the exit code is the agent''s and nothing else changes' $r '3|7'
Check 'metrics: start and end of one id, with the code' "$((Spooled '.start.json' | ConvertFrom-Json).id -eq $end.id)|$($end.code)|$($end.cmd)|$($end.timeout)" 'True|3|claude -p --model haiku|30'
Check 'metrics: claude runs under that id, and the copy holds only what this run wrote' "$($out.Trim())" "-p --model haiku --session-id $($end.id)"
for ($i = 0; $i -lt 100 -and -not (Test-Path "$mt\calls.txt"); $i++) { Start-Sleep -Milliseconds 100 }
Check 'metrics: the recorder is started to drain, in its own folder so no worktree is held open' "$(@(Get-Content "$mt\calls.txt")[0])" "drain $(Split-Path $rp)"
Save-Metric 'accept' @{ ok = $false }
Check 'metrics: the caller''s verdict joins the same id' "$((Spooled '.accept.json' | ConvertFrom-Json).ok)|$(Test-Path "$spool\$($end.id).accept.json")" 'False|True'
$r = Step-Agent 'findstr nomatch'; Save-Metric 'accept' @{ ok = $true }
Check 'metrics: a command that is no agent spools nothing' "$r|$(@(Get-ChildItem $spool).Count)" '1|7|0'
Set-Content "$mt\bin\slow" x; $r = Step-Agent -timeout 2; Remove-Item "$mt\bin\slow"
Check 'metrics: a timeout is recorded as one' "$r|$((Spooled '.end.json' | ConvertFrom-Json).code)" '-1|0|timeout'   # 0 is taskkill's, as before
# a recording that fails changes nothing for the step
Start-Sleep 1; Set-Content $log 'x'; $held = [IO.File]::Open($log, 'Open', 'Read', 'Write'); try { $r = Step-Agent } finally { $held.Dispose() }
Check 'metrics: a log that cannot be read back is recorded without its copy' "$r|$([bool](Spooled '.end.json'))|$([bool](Spooled '.log'))|$(Test-LimitHit $log)" '3|7|True|False|False'
Remove-Item $spool -Recurse -Force; Set-Content $spool x
Check 'metrics: a spool that cannot be written' "$(Step-Agent)" '3|7'
Remove-Item $spool
Set-Content $rp 'import time; time.sleep(30)'
Check 'metrics: a slow recorder is not waited for' "$(Step-Agent)|$($global:took -lt 8)" '3|7|True'
Set-Content $rp "import sys; sys.exit('boom')"
Check 'metrics: a recorder that fails' "$(Step-Agent)" '3|7'
function Get-Item { throw 'denied' }; Remove-Item $log
Check 'metrics: a start that fails runs the original command' "$(Step-Agent)|$((Get-Content $log) -join '')|$(@(Get-ChildItem $spool -ErrorAction SilentlyContinue).Count)" '3|7|-p --model haiku|0'
Remove-Item function:Get-Item
$env:PATH = "$mt\bin;$env:SystemRoot\System32"
Check 'metrics: no python' "$(Step-Agent)" '3|7'
$env:PATH = $oldPath; Remove-Item $mt, $spool, (Split-Path $rp) -Recurse -Force -ErrorAction SilentlyContinue; $script:mx = $null

# checks gate against a throwaway local repo (no GitHub)
$tmp = Join-Path $env:TEMP "wf-gate-$PID"; $Repo = Join-Path $tmp 'work'; $default = 'master'; $TimeoutMin = 1
New-Item -ItemType Directory -Force $tmp | Out-Null
$prev = $ErrorActionPreference; $ErrorActionPreference = 'Continue'   # git reports progress on stderr
cmd /c "git init -q --bare -b master `"$tmp\origin.git`" 2>nul"
cmd /c "git clone -q `"$tmp\origin.git`" `"$Repo`" 2>nul"
Push-Location $Repo
New-Item -ItemType Directory .ai | Out-Null
function Commit([string]$branch, [string]$checks) {
    cmd /c "git checkout -q -B $branch 2>nul"
    [IO.File]::WriteAllText("$Repo\.ai\checks.sh", $checks)
    cmd /c "git add -A 2>nul & git -c user.name=t -c user.email=t@t commit -q --allow-empty -m x 2>nul & git push -q -f -u origin $branch 2>nul"
}
Commit 'master' "echo checks ok`nexit 0`n"
cmd /c "git checkout -q -B issue-1 2>nul & git -c user.name=t -c user.email=t@t commit -q --allow-empty -m work 2>nul & git push -q -u origin issue-1 2>nul"
Check 'gate: passing checks' (Invoke-Checks 1 "$tmp\c1.log") ''
# gate.ps1 end to end on issue-1: a fake gh first on PATH answers and logs, the repo and the checks are real
$sha1 = "$(git rev-parse origin/issue-1)"; $gh = "$tmp\ghbin"; New-Item -ItemType Directory $gh -Force | Out-Null
Set-Content "$gh\gh.cmd" "@echo off`r`necho %*>> `"%~dp0gh.log`"`r`necho %* | findstr /c:`"repo view`" >nul && (echo master& exit /b 0)`r`necho %* | findstr /c:baseRefName >nul && (echo master& exit /b 0)`r`necho %* | findstr /c:headRefOid >nul && (type `"%~dp0sha.txt`"& exit /b 0)`r`nexit /b 0"
Set-Content "$gh\sha.txt" $sha1; Set-Content "$tmp\triage.log" 'EVIDENCE: none'
$oldPath = $env:PATH; $oldLa = $env:LOCALAPPDATA; $env:PATH = "$gh;$env:PATH"; $env:LOCALAPPDATA = "$tmp\la"
function GateRun { $global:out = powershell -NoProfile -File (Join-Path $scripts 'gate.ps1') -Issue 1 -Pr 1 -TriageLog "$tmp\triage.log" -Merge; $LASTEXITCODE }
function GateMerges { @(Get-Content "$gh\gh.log" -ErrorAction SilentlyContinue | Where-Object { $_ -like "pr merge 1 --squash --delete-branch --match-head-commit $sha1*" }).Count }
Check 'gate.ps1: a clean PR merges by its head sha' "$(GateRun)|$($global:out[-1])|$(GateMerges)" '0|GATE: merged|1'
Set-Content "$Repo\stray.txt" x
Check 'gate.ps1: an untracked file fails the gate and merges nothing more' "$(GateRun)|$($global:out[-1])|$(GateMerges)" '1|GATE: failed|1'
Remove-Item "$Repo\stray.txt"; $env:PATH = $oldPath; $env:LOCALAPPDATA = $oldLa
. (Join-Path $scripts 'evidence.ps1')
Check 'head: the commit being merged, clean' (Get-HeadProblem 1 $sha1) ''
Check 'head: another commit' ((Get-HeadProblem 1 ('0' * 40)) -match 'not the PR head') $true
Check 'head: no such branch' ((Get-HeadProblem 9 $sha1) -match 'Cannot check out') $true
Set-Content "$Repo\stray.txt" x
Check 'head: an untracked file' ((Get-HeadProblem 1 $sha1) -match 'uncommitted or untracked') $true
Remove-Item "$Repo\stray.txt"; Add-EvidenceExclude $Repo; New-Item -ItemType Directory "$Repo\.evidence\issue-1" -Force | Out-Null; Set-Content "$Repo\.evidence\issue-1\a.png" x
Check 'head: ignored captures do not count' (Get-HeadProblem 1 $sha1) ''
cmd /c "git checkout -q master 2>nul"
Commit 'issue-2' "exit 0`n# weakened`n"
Check 'gate: PR that edits checks.sh is refused' ((Invoke-Checks 2 "$tmp\c2.log") -match 'changes `.ai/checks.sh`') $true
cmd /c "git checkout -q master 2>nul"
Commit 'master' "echo boom`nexit 3`n"
cmd /c "git checkout -q -B issue-3 2>nul & git push -q -u origin issue-3 2>nul"
Check 'gate: failing checks reported' ((Invoke-Checks 3 "$tmp\c3.log") -match 'exit code 3[\s\S]*boom') $true
Pop-Location
$ErrorActionPreference = $prev

# --- milestone close-out counts the issues, not GitHub's counters ---
function gh { $global:states }
foreach ($c in @(@('CLOSED CLOSED', $true), @('CLOSED OPEN', $false), @('OPEN', $false), @('', $false))) {
    $global:states = -split $c[0]
    Check "milestone done: '$($c[0])'" (Test-MilestoneDone 1) $c[1]
}
Remove-Item function:gh

# --- run.ps1 parses ---
$errs = $null
foreach ($f in 'review.ps1', 'gates.ps1', 'evidence.ps1', 'worktree.ps1', 'next-issue.ps1', 'gate.ps1', 'agent.ps1', 'claim.ps1', 'run.ps1') {
    $ast = [System.Management.Automation.Language.Parser]::ParseFile((Join-Path $scripts $f), [ref]$null, [ref]$errs)
    Check "$f has no syntax errors" $errs.Count 0
}
$params = $ast.ParamBlock.Parameters | ForEach-Object { $_.Name.VariablePath.UserPath }
$reused = $ast.FindAll({ $args[0] -is [System.Management.Automation.Language.AssignmentStatementAst] }, $true) | Where-Object { $params -contains $_.Left.VariablePath.UserPath -and $_.Left.VariablePath.UserPath -cnotin $params }
Check 'run.ps1 never reuses a parameter name in another case' (@($reused).Count) 0
$big = "diff --git a/x b/x`n+" + ('y' * 50) + "`ndiff --git a/z b/z`n+ok"
Check 'Limit-Diff cuts only the oversized file' (Limit-Diff $big 40) "diff --git a/x b/x`n[diff omitted: 71 chars, too large to review here]`ndiff --git a/z b/z`n+ok"
$root = Split-Path $PSScriptRoot -Parent
$used = [regex]::Matches((Get-Content -Raw (Join-Path $scripts 'run.ps1')) + (Get-Content -Raw (Join-Path $scripts 'review.ps1')) + (Get-Content -Raw (Join-Path $scripts 'gates.ps1')), "(?:Get-Prompt '|prompt = ')([\w-]+)'") | ForEach-Object { $_.Groups[1].Value } | Sort-Object -Unique
Check 'the plan prompt asks for evidence' ([bool]((Get-Content -Raw (Join-Path $root 'prompts\plan.md')) -match 'the evidence that proves it')) $true
Check 'every prompt the runner names exists' (@($used | Where-Object { -not (Test-Path (Join-Path $root "prompts\$_.md")) }) -join ',') ''
$p = Get-Prompt 'plan' @{ FINDINGS = 'F-MARK'; BRIEF = 'B-MARK' }
Check 'runner prompts: rules, then RESULT, then findings and brief' (@('Do not merge', 'RESULT: done', 'F-MARK', 'B-MARK' | ForEach-Object { $p.IndexOf($_) }) -join ',' -match '^(\d+),(\d+),(\d+),(\d+)$' -and [int]$Matches[1] -lt [int]$Matches[2] -and [int]$Matches[2] -lt [int]$Matches[3] -and [int]$Matches[3] -lt [int]$Matches[4]) $true
Check 'runner prompts: rule 5 still sends a question to the issue' ($p.Contains('comment the exact question on the issue and stop.')) $true
$ruleLines = Get-Content (Join-Path $root 'prompts\rules.md')
foreach ($n in 'plan', 'implement-issue', 'fix-review') {
    $q = Get-Prompt $n @{}; $l = $q -split '\r?\n'
    Check "runner prompts: $n has every rule but BLOCKED as a whole line, then RESULT, no BLOCKED" (@($ruleLines | Where-Object { $_ -cnotmatch 'BLOCKED:' -and $l -cnotcontains $_ }).Count + [int]($q -cmatch 'BLOCKED:') + [int](@($l | Where-Object { $_ -cmatch '^- End your final message with one line:' -and $_ -cmatch 'credentials or access' -and $_ -cmatch 'needs-human' }).Count -ne 1)) 0
}

# --- plan phase: major = sub-issue and a revision, minor = go on; findings never park ---
. (Join-Path $scripts 'review.ps1')
$global:verdicts = 'major', 'minor'; $global:calls = @()
function gh { $global:calls += "$args" + $(if ($args -contains '--body-file') { ' ' + [IO.File]::ReadAllText($args[-1]) }); if ("$args" -match '^issue view') { '{"comments":[{"body":"## Plan"}]}' } elseif ("$args" -match '^issue create') { 'https://x/issues/7' } }
function Get-Brief { 'b' }; function Get-Prompt { 'p' }; function Invoke-Claude { }; function Say { }; function Get-LogTail { 'F' }
function Get-Verdict { $v, $global:verdicts = $global:verdicts; @{ verdict = $v; reviewer = 'codex'; log = 'l' } }
Check 'plan phase: major then minor goes on without parking' (Invoke-PlanPhase 1 'text' 'base') ''
Check 'plan phase: major opens and closes a sub-issue' (@($global:calls -match '^issue (create|close 7)').Count) 2
Check 'plan phase: minor findings go to the implementer' (@($global:calls -match 'Plan accepted with open findings').Count) 1
$pb = Join-Path $env:TEMP "wf-plan-$PID"; Set-Content "$pb-plan1.log" "question`nRESULT: needs-human"; $global:verdicts = 'accept'
Check 'plan phase: a planner that asks a human plans again, never parks' "$(Invoke-PlanPhase 1 'text' $pb)|$($global:verdicts)" '|'
Remove-Item "$pb-plan1.log"
function gh { $global:calls += "$args" }; $global:calls = @()
Check 'sub-issue not created: returns 0, links nothing' "$(New-SubIssue 1 't' 'f') $($global:calls.Count)" '0 1'
Remove-Item function:gh

# --- worktrees, locks, resume ---
. (Join-Path $PSScriptRoot 'worktree-tests.ps1')

# --- PR loop and visual gate ---
. (Join-Path $PSScriptRoot 'visual-tests.ps1')

# --- project_plugins.py against a fake claude ---
$pp = "$tmp\pp"; New-Item -ItemType Directory "$pp\.claude" -Force | Out-Null
Set-Content "$pp\claude.cmd" "@echo off`r`necho %* >> `"%~dp0calls.log`"`r`nif `"%2`"==`"list`" (echo [{`"id`":`"c@m`"}]) else (echo [])"
Set-Content "$pp\.claude\settings.json" '{"enabledPlugins":{"a@m":true,"b@m":false,"c@m":true},"extraKnownMarketplaces":{"m":{"source":{"source":"github","repo":"o/r"}}}}'
$oldPath = $env:PATH; $env:PATH = "$pp;$env:PATH"; $env:CLAUDE_PROJECT_DIR = $pp
$null = python (Join-Path $root 'hooks\project_plugins.py')
$env:PATH = $oldPath; Remove-Item Env:CLAUDE_PROJECT_DIR
Check 'project plugins: updates what it has, adds the marketplace, installs only what is enabled' ((Get-Content "$pp\calls.log" | ForEach-Object { $_.Trim() }) -join '|') 'plugin list --json|plugin update c@m --scope project|plugin marketplace list --json|plugin marketplace add o/r|plugin install a@m --scope project'

# --- agents: the 8 role agents of the plugin ---
# name, model, end of description, ends with a verdict (named in rules.md)
$agents = @(
    @('investigator', 'sonnet', 'Models: Light haiku, Default sonnet, Deep opus, Complex fable. Advisors: Neon (Complex).', $false),
    @('planner', 'opus', 'Models: Light sonnet, Default opus, Deep fable. Advisors: Neon (Light, Default), Astra (Deep).', $false),
    @('plan-reviewer', 'fable', 'Models: fable.', $true),
    @('implementer', 'sonnet', 'Models: sonnet; escalation opus takes over after five blocked attempts, to completion.', $false),
    @('code-reviewer', 'fable', 'Models: fable.', $true),
    @('runtime-tester', 'sonnet', 'Models: sonnet.', $true),
    @('functional-tester', 'sonnet', 'Models: sonnet. Advisors: Sol, Neon.', $true),
    @('visual-tester', 'opus', 'Models: opus. Advisors: Sol, Neon.', $true)
)
$rules = Get-Content (Join-Path $root 'prompts\rules.md')
$vl = @($rules -cmatch 'VERDICT:')
$bl = @($rules -cmatch 'BLOCKED:')
Check 'agents: rules.md has one BLOCKED line with exactly the three kinds' "$($bl.Count)|$(([regex]::Matches($bl[0], '`([a-z-]+)`') | ForEach-Object { $_.Groups[1].Value }) -join '|')" '1|technical|invalid-plan|external'
Check 'agents: agents/ holds exactly the 8 files' ((Get-ChildItem (Join-Path $root 'agents') -File | ForEach-Object Name | Sort-Object) -join ',') (($agents | ForEach-Object { "$($_[0]).md" } | Sort-Object) -join ',')
Check 'agents: rules.md has one verdict line, naming the agents that end with it' "$($vl.Count)|$(([regex]::Match($vl[0], '^- The (.+) agents end').Groups[1].Value -split ', | and ' | Sort-Object) -join ',')" "1|$((($agents | Where-Object { $_[3] } | ForEach-Object { $_[0] }) | Sort-Object) -join ',')"
Check 'agents: the verdict lines are exactly the two literals' (([regex]::Matches($vl[0], '`(VERDICT: [^`]+)`') | ForEach-Object { $_.Groups[1].Value }) -join '|') 'VERDICT: ACCEPTED|VERDICT: NEED CHANGES'
Check 'agents: the verdict pattern takes both and nothing near them' (@('VERDICT: ACCEPTED', 'VERDICT: NEED CHANGES') -cmatch '^VERDICT: (ACCEPTED|NEED CHANGES)$').Count 2
Check 'agents: the verdict pattern refuses a variant' (@('VERDICT: accept', 'VERDICT: NEED', 'VERDICT: ACCEPTED.') -cmatch '^VERDICT: (ACCEPTED|NEED CHANGES)$').Count 0
$advisorNames = 'Neon|Terra|Astra|Sol'
Check 'agents: advisor notes are in rules.md and in no agent' ((@($rules -cmatch 'advisor notes').Count), (@(Get-ChildItem (Join-Path $root 'agents') -File | Select-String -SimpleMatch 'advisor notes').Count) -join '|') '1|0'
foreach ($a in $agents) {
    $n = $a[0]; $text = Get-Content -Raw (Join-Path $root "agents\$n.md")
    $fm = if ($text -match '(?s)^---\r?\n(.*?)\r?\n---\r?\n') { $Matches[1] } else { '' }
    $desc = [regex]::Match($fm, '(?m)^description: (.+?)\r?$').Groups[1].Value
    Check "agents: $n name and model" ("$([regex]::Match($fm, '(?m)^name: (.+?)\r?$').Groups[1].Value)|$([regex]::Match($fm, '(?m)^model: (.+?)\r?$').Groups[1].Value)") "$n|$($a[1])"
    Check "agents: $n description ends as the diagram says" ($desc.EndsWith($a[2], [StringComparison]::Ordinal) -and ($desc -cnotmatch "Models: [^.]*\b($advisorNames)\b")) $true
    Check "agents: $n model is not an advisor" ($a[1] -cin 'haiku', 'sonnet', 'opus', 'fable') $true
    Check "agents: $n line 1 names it and points to rules.md" ($text -cmatch ('(?m)^---\r?\n(?:.*\r?\n)*?---\r?\n' + [regex]::Escape("You are the ai-workflow $n agent. Read `${CLAUDE_PLUGIN_ROOT}/prompts/rules.md first: those hard rules bind you.") + '\r?$')) $true
    if ($a[3]) { Check "agents: $n names its verdict only as the rule's words" ($text -cmatch '\bACCEPTED\b' -and $text -cmatch '\bNEED CHANGES\b' -and $text -notmatch '\bneeds changes\b' -and $text -cnotmatch '\baccepted\b') $true }
    Check "agents: $n repeats no rule" (@($rules | Where-Object { $_ -match '^- ' } | Where-Object { $text.Contains($_.Substring(0, [Math]::Min(40, $_.Length))) }).Count + [int]($text -cmatch 'Hard rules|VERDICT|RESULT:|BLOCKED:')) 0
}

# toolkit: agents that run or validate asset, image and audio work read API.md and report PASS/WAIT/FAIL, only for a repo that pins Tools/*.ref
foreach ($n in 'implementer', 'runtime-tester', 'functional-tester') {
    $pinned = @(Get-Content (Join-Path $root "agents\$n.md") | Where-Object { $_ -match 'Tools/\*\.ref' })
    Check "toolkit: $n uses the CLIs' API.md and PASS/WAIT/FAIL lines, only if Tools/*.ref is pinned" ($pinned.Count -eq 1 -and $pinned[0] -match '^(- )?If the repo pins' -and $pinned[0] -match 'API.md`, not its source' -and $pinned[0] -match '`PASS`, `WAIT` or `FAIL`') $true
}
# agents/ and prompts/ are two full texts: every shared bullet of a prompt must read the same in its agent
foreach ($p in 'implementer:implement-issue', 'planner:plan', 'investigator:brief', 'code-reviewer:review', 'plan-reviewer:plan-review') {
    $a, $b = $p -split ':'
    $agent = Get-Content (Join-Path $root "agents\$a.md")
    $drift = @(Get-Content (Join-Path $root "prompts\$b.md") | Where-Object { $_ -match '^- ' } | ForEach-Object { $_ -replace '\{\{ISSUE\}\}', '<n>' } | Where-Object { $_ -notmatch '\{\{' -and $agent -cnotcontains $_ })
    Check "drift: every bullet of prompts/$b.md is in agents/$a.md ($($drift -join ' / '))" $drift.Count 0
}
Check 'toolkit: the runner prompt carries the same implementer line'(@(Get-Content (Join-Path $root 'prompts\implement-issue.md') | Where-Object { $_ -match 'API.md`, not its source' }).Count) 1

# --- command: /ai-workflow:issue runs the phases itself with the role agents ---
$cmd = Get-Content -Raw (Join-Path $root 'commands\issue.md')
$chains = [regex]::Matches($cmd, 'rungs: Neon `([^`]+)`, Astra `([^`]+)`'); $review = Get-Content -Raw (Join-Path $scripts 'review.ps1')
$rungs = @($chains | ForEach-Object { $_.Groups | Select-Object -Skip 1 } | ForEach-Object { $_.Value -split ';' })
Check 'issue command: advisor rungs are rungs of the review.ps1 ladder' ($chains.Count -eq 1 -and $rungs.Count -ge 4 -and -not @($rungs | Where-Object { $t, $m = $_ -split ' ', 2; $review -notmatch "$t = '$([regex]::Escape($m))'" })) $true
$phases = 'Claim', 'Depth', 'Investigate', 'Plan', 'Plan review', 'Develop', 'Integration and build', 'Code review', 'QA', 'Final acceptance', 'Delivery'
$at = @($phases | ForEach-Object { [regex]::Match($cmd, "(?m)^\d+\. $([regex]::Escape($_))\b").Index })
Check 'issue command: the phases are numbered steps, in order' ((@($at | Where-Object { $_ -gt 0 }).Count -eq $phases.Count) -and (($at | Sort-Object) -join ',') -eq ($at -join ',')) $true
function Test-Order($t, [string[]]$parts) { $at = -1; foreach ($x in $parts) { $i = $t.IndexOf($x, [Math]::Max($at, 0), [StringComparison]::Ordinal); if ($i -lt 0 -or ($at -ge 0 -and $i -le $at)) { return $false }; $at = $i }; $true }
$kind = { param($n) [regex]::Match($cmd, "(?m)^- ``$n``:.*$").Value }
Check 'issue command: technical retries on sonnet, then opus, then invalid-plan' (Test-Order (& $kind 'technical') 'implementer', 'sonnet', 'different approach', 'five distinct failed attempts', 'opus', 'to completion', 'never stop the issue', 'any other agent', 'opus', 'until it answers') $true
Check 'issue command: invalid-plan goes to step 4, then step 5 even on Light' (Test-Order (& $kind 'invalid-plan') 'step 4', 'step 5', 'Light included', 'before any further development') $true
$ext = & $kind 'external'
Check 'issue command: external comments, releases, checks the release, stops, never merges' ((Test-Order $ext 'gh issue comment N', 'No label, no merge, no question', 'cd', 'claim.ps1 -Issue N -Release', '#N RELEASED', 'stop') -and $ext -match 'BLOCKED: external: <what> \S+ unblocks when <condition>' -and $ext -notmatch 'gate\.ps1|-Merge|needs-human') $true
Check 'issue command: step 5 keeps plan review for a revised plan on Light' ([regex]::Match($cmd, '(?m)^5\. Plan review.*$').Value.Contains('except for a plan revised after `invalid-plan`')) $true
Check 'issue command: review verdicts are posted on GitHub' ((Test-Order $cmd 'Post each reply with `gh issue comment N --body-file`', 'Major: the planner revises') -and (Test-Order $cmd 'Post each reply with `gh pr comment P --body-file`', 'Major: the implementer fixes')) $true
Check 'issue command: an open external blocker is checked before the claim' (Test-Order ([regex]::Match($cmd, '(?m)^1\. Claim.*$').Value) 'latest issue comment starts with `BLOCKED: external:`', 'If it holds', 'Unblocked:', 'does not hold', 'stop with no claim and no new work', 'claim.ps1 -Issue N') $true
Check 'issue command: claims the issue and releases it' ($cmd -match 'claim\.ps1 -Issue' -and $cmd -match 'claim\.ps1 -Issue \S+ -Release') $true
Check 'issue command: no nested session, no runner' ($cmd -match 'claude -p' -or $cmd -match 'run\.ps1 -') $false
$called = @([regex]::Matches($cmd, 'subagent_type: ai-workflow:([\w-]+)') | ForEach-Object { $_.Groups[1].Value } | Sort-Object -Unique)
Check 'issue command: calls exactly the 8 role agents' ($called -join ',') (($agents | ForEach-Object { $_[0] } | Sort-Object) -join ',')
Check 'issue command: depths and the posted reason' (@('Light', 'Default', 'Deep', 'Complex', 'Depth:') | Where-Object { $cmd -cnotmatch [regex]::Escape($_) }).Count 0
Check 'issue command: Light skips exactly plan review and code review' ((@($cmd -split '\r?\n' | Where-Object { $_ -cmatch 'Skipped on Light' } | ForEach-Object { ($_ -replace '^\d+\. ').Split(':')[0] })) -join ',') 'Plan review,Code review'
Check 'issue command: testers reported on the PR, visual verdict to the gate' (@('gh pr comment', '-TriageLog', '-Digest', '-Verdict') | Where-Object { $cmd -cnotmatch [regex]::Escape($_) }).Count 0
$lim = @([regex]::Matches($cmd, '(Plan review|Code review|QA): at most (\d+) rounds') | ForEach-Object { [int]$_.Groups[2].Value })
Check 'issue command: QA at most 5 rounds; reviews climb the ladder to a final verdict' ($lim.Count -eq 1 -and $lim[0] -le 5 -and $cmd.Contains('Round 13 is the final verdict')) $true
Check 'issue command: escalates, and no merge on a major finding at the top' ($cmd -match 'Escalat' -and $cmd -match 'no merge') $true
Check 'issue command: the gate is the only merge, then closes the issue' ($cmd -match 'gate\.ps1[^\n]*-Merge' -and $cmd -notmatch 'gh pr merge|--squash' -and $cmd -match 'gh issue close') $true
Check 'issue command: run.ps1 still takes -Issue and /run launches it' ((Get-Content -Raw (Join-Path $root 'scripts\run.ps1')) -match '\$Issue' -and (@('claude -p ''/ai-workflow:issue N''', 'run.ps1', '-Issue N', '-MaxIssues 0') | Where-Object { -not (Get-Content -Raw (Join-Path $root 'commands\run.md')).Contains($_) }).Count -eq 0) $true

# --- command: /ai-workflow:run, the milestone close-out in run.ps1 ---
Check 'run.ps1: -MaxIssues 0 runs only the close-out, after the issue loop' (Test-Order (Get-Content -Raw (Join-Path $scripts 'run.ps1')) 'for ($n = 0; $n -lt $MaxIssues', 'Invoke-Issue $issue $lock', 'if (-not $MaxIssues) { Invoke-Closeouts }') $true


# the one-line commands of run.md, run here against fakes
$run = Get-Content -Raw (Join-Path $root 'commands\run.md')
function Snippet([string]$marker, [string]$text = $run) { ([regex]::Matches($text, '`([^`\r\n]+)`') | ForEach-Object { $_.Groups[1].Value } | Where-Object { $_.Contains($marker) } | Select-Object -First 1) -creplace '(?<!\w)N(?!\w)', '7' -replace '\$\{CLAUDE_PLUGIN_ROOT\}', $root }
$rt = Join-Path $env:TEMP "wf-run-$PID"; New-Item -ItemType Directory "$rt\bin", "$rt\bare", "$rt\own\.claude" -Force | Out-Null; Set-Content "$rt\own\.claude\settings.json" '{}'
Set-Content "$rt\bin\gh.ps1" 'Get-Content (Join-Path $PSScriptRoot $(if ($args[0] -eq "issue") { "issues.json" } else { "ms.json" }))'   # a .cmd fake would split the API URL at its &
Set-Content "$rt\bin\issues.json" '[{"number":1,"body":"","milestone":{"number":1,"title":"M"}},{"number":2,"body":"","milestone":{"number":1,"title":"M"}},{"number":3,"body":"Depends on #1","milestone":{"number":1,"title":"M"}},{"number":4,"body":"","milestone":null}]'
Set-Content "$rt\bin\ms.json" '[{"number":1,"title":"M"}]'
$pick = (Snippet 'next-issue.ps1') -replace '<cwd>', $PSScriptRoot
$oldPath = $env:PATH; $env:PATH = "$rt\bin;$env:PATH"
$picked = @($pick.Replace(" -Milestone 'M' -Exclude 1,2", ' -Exclude 1'), $pick, $pick.Replace(" -Milestone 'M'", '') | ForEach-Object { "$(Invoke-Expression $_)" })
$env:PATH = $oldPath
Check 'run command: picks skip excluded issues and wait for dependencies' ($picked -join '|') '2||4'
function gh { if ("$args" -match '^pr list') { return $global:mergedPr }; $global:views++; if ("$args" -match '-q \.body') { $global:body -split "`n" } else { ConvertTo-Json -Compress -Depth 4 @{ comments = @($global:comments | ForEach-Object { @{ body = $_ } }) } } }
$pre = [scriptblock]::Create((Snippet 'gh pr list --head'))
$global:mergedPr = '9'; $global:views = 0; $global:comments = @('BLOCKED: external: x')
Check 'run command: a merged issue-N PR is delivered, nothing else read' "$(& $pre)|$global:views" 'merged #9|0'
$global:mergedPr = $null
foreach ($c in @(@(@('BLOCKED: external: x', 'Parked: y'), 'BLOCKED: external: x'), @(@('BLOCKED: external: x', 'Unblocked: z'), ''), @(@('BLOCKED: external: x', 'Unblocked: z', 'BLOCKED: external: y', 'see BLOCKED: external: z'), 'BLOCKED: external: y'), @(@(), ''))) {
    $global:comments = $c[0]
    Check "run command: of $($c[0].Count) comments, the open blocker is '$($c[1])'" (& $pre) $c[1]
}
$route = [scriptblock]::Create((Snippet 'gates.ps1'))
$ac = "`n### Acceptance criteria`n`n- [ ] x"
$routes = @("### Type`n`nInvestigation`n`n### Size`n`nSmall$ac", "### Size`n`nLarge$ac", "### Size`n`ninvestigation$ac", "### Size`n`nmedium$ac", "no size$ac", "### Size`n`nStandard`n", "### Size`n`nSmall$ac", "### Size`n`nStandard$ac") |
    ForEach-Object { $global:body = $_; & $route }
Check 'run command: only a small or standard issue with criteria goes to /issue' ($routes -join ',') 'runner,runner,runner,runner,runner,runner,issue,issue'
Remove-Item function:gh
$launch = [scriptblock]::Create(((Snippet 'claude -p') -replace '<logs>', $rt -replace '<stamp>', 's'))
function claude { $global:launched = "$args" }
$enc = [Console]::OutputEncoding
$got = foreach ($d in 'bare', 'own') { Push-Location "$rt\$d"; & $launch; Pop-Location; $global:launched.Trim() }
[Console]::OutputEncoding = $enc; Remove-Item function:claude
$both = "-p /ai-workflow:issue 7 --permission-mode bypassPermissions --setting-sources project --plugin-dir $root --no-chrome --output-format stream-json --verbose"
$lean = 'Bash,Read,Edit,Write,Grep,Glob'
Check 'run command: a nested session without project settings is lean, plus Agent and PowerShell' $got[0] "$both --strict-mcp-config --tools $lean,Agent,PowerShell"
Check 'run command: a project with its own settings keeps its tools, never the user level' $got[1] $both
$classify = Snippet '"type":"result"'
$kinds = foreach ($l in '{"type":"system"}', '{"type":"result","is_error":true,"result":"API Error: 529"}', '{"type":"result","is_error":false,"result":"merged PR #5"}') {
    Set-Content "$rt\c.jsonl" $l; & ([scriptblock]::Create($classify.Replace('<log>', "$rt\c.jsonl")))
}
Check 'run command: no result or an error result is retried, else the report' ($kinds -join '|') 'retry|retry|merged PR #5'
Remove-Item $rt -Recurse -Force
Check 'run command: logs folder, precheck, route, launch, in that order' (Test-Order $run 'New-Item -ItemType Directory -Force', 'gh pr list --head', 'gates.ps1', 'claude -p') $true
Check 'run command: retry, close-out and every summary result are named' ((@('fewer than 3', 'Start-Sleep 900', '60 relaunches', 'precheck again', '-MaxIssues 0', '-CloseoutRounds 0', 'merged PR #P', 'already merged', 'blocked external', 'parked', 'held by another session', 'split into', 'investigated, closed', 'waiting on #', 'not launched: limit', 'show the error line and stop') | Where-Object { -not $run.Contains($_) }) -join ',') ''
Check 'run command: never merges or releases' ($run -match 'gate\.ps1|gh pr merge|claim\.ps1') $false

# --- commands: /ai-workflow:check and /ai-workflow:cleanup ---
$check = Get-Content -Raw -Encoding UTF8 (Join-Path $root 'commands\check.md')
$clean = Get-Content -Raw -Encoding UTF8 (Join-Path $root 'commands\cleanup.md')
Check 'check command: temp folder, snapshot, copy, audit, compare, only then the issue' (Test-Order $check 'NewGuid', 'Get-FileHash', 'ls-files -co --exclude-standard', 'code-audit', 'ai-workflow:investigator', 'Compare-Object', 'gh issue create', 'Remove-Item') $true
Check 'check command: the plan says what was audited' (Test-Order $check 'Audited:', 'local changes:', '(local change)') $true
Check 'check command: a clean audit still files its plan, then closes it' (Test-Order $check 'gh issue create', 'No step: nothing to clean up.', 'file it the same way', 'gh issue close <url>', 'the issue URL') $true
Check 'check command: the plan is marked blocked, so run and issue leave it to cleanup' (Test-Order $check 'gh issue create', "gh issue comment <url> --body 'BLOCKED: external: a cleanup plan runs only through /ai-workflow:cleanup", 'unblocks when this issue is closed', 'Remove-Item') $true
Check 'cleanup command: a plan that kept nothing is closed' (Test-Order $clean 'nothing was kept', 'gh issue close N', 'Else write a body file') $true
Check 'check command: never claims, commits or merges' ($check -match 'claim\.ps1|gate\.ps1|git commit|git push|gh pr') $false
Check 'check command: reuses the code-audit skill, no checklist of its own' ($check -match 'Skill tool' -and $check -match 'the code-audit skill is not available' -and $check -notmatch '### Agent' -and @($check -split '\r?\n').Count -le 30) $true
Check 'cleanup command: claim, baseline, tests, steps, PR, gate, release, in order' (Test-Order $clean 'Cleanup plan:', 'not a cleanup plan', 'state merged', 'claim.ps1 -Issue N', 'ls-remote --exit-code', 'cleanup step <k>:', 'commits after the last such revert', '.ai/checks.sh', 'status --porcelain` not empty', 'tests fail before any change', 'STALE:', 'leave it uncommitted', 'add -A', 'git -C W write-tree', 'still prints `$i`', 'git -C W commit', 'push -u origin issue-N', 'reset --hard $s', 'tests fail after reverting', 'After:', 'gh pr create', 'gh pr edit', 'step 7', 'headRefOid', '-Merge', 'HEAD:', '-Release') $true
Check 'cleanup command: no clean -x, no second worktree, only the gate merges' ($clean -match '-fdx|-ffdx|worktree add|gh pr merge|--squash') $false

# their one-line commands, run on a temp repo with a bare origin
$cl = Join-Path $env:TEMP "wf-clean-$PID"; $r = "$cl\repo"; New-Item -ItemType Directory "$cl\t\src", "$r\logs" -Force | Out-Null
$prev = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
git init -q --bare "$cl\origin"; git -C $r init -q; git -C $r config user.email t@t; git -C $r config user.name t; git -C $r config core.autocrlf false
Set-Content "$r\.gitignore" 'logs/'; Set-Content "$r\a.txt" one; Set-Content "$r\gone.txt" x; git -C $r add -A; git -C $r commit -qm A; git -C $r remote add origin "$cl\origin"; git -C $r push -q origin HEAD:master HEAD:issue-7
$a = git -C $r rev-parse HEAD
$odd = 'new\' + [char]0xE9 + '.txt'; New-Item -ItemType Directory "$r\new" | Out-Null
Set-Content "$r\a.txt" edited; Set-Content -LiteralPath "$r\$odd" u; Set-Content "$r\logs\keep.txt" keep; Remove-Item "$r\gone.txt"
function Fill([string]$s) { $s -creplace '(?<![\w$])R(?!\w)', $r -creplace '(?<![\w$])T(?!\w)', "$cl\t" -creplace '(?<![\w$])A(?!\w)', "$cl\t\src" }
$snap = [scriptblock]::Create((Fill (Snippet 'Get-FileHash' $check)))
function Snap { & $snap; (Get-Content -Raw "$cl\t\before.txt") }
$s1 = Snap; $enc = [Console]::OutputEncoding
& ([scriptblock]::Create((Fill (Snippet 'ls-files -co' $check)))); [Console]::OutputEncoding = $enc
Check 'check copy: edits and untracked files, nothing ignored, deleted or of git' "$(Get-Content "$cl\t\src\a.txt")|$(Test-Path -LiteralPath "$cl\t\src\$odd")|$(@('logs', 'gone.txt', '.git' | Where-Object { Test-Path "$cl\t\src\$_" }).Count)" 'edited|True|0'
Set-Content "$cl\t\src\Cargo.lock" x
Check 'check snapshot: a write to the copy changes nothing in the repo' ((Snap) -ceq $s1) $true
Set-Content "$r\logs\keep.txt" changed
Check 'check snapshot: an edit to an ignored file shows' ((Snap) -ceq $s1) $false

function CleanLine([string]$marker) { [scriptblock]::Create(((Snippet $marker $clean) -replace '(?<![\w$])W(?!\w)', $r -replace '<default>', 'master')) }
git -C $r checkout -qf -B issue-7 $a; Set-Content "$r\b.txt" local; git -C $r add -A; git -C $r commit -qm local; Set-Content "$r\a.txt" dirty; Set-Content "$r\u.txt" x
$out = & (CleanLine 'ls-remote --exit-code')
Check 'cleanup baseline: origin/issue-N, local commits and leftovers dropped, ignored files kept' "$out|$(git -C $r rev-parse HEAD)|$(git -C $r status --porcelain)|$(Get-Content "$r\logs\keep.txt")" "BASELINE: origin/issue-7|$a||changed"
git -C $r push -q origin --delete issue-7; git -C $r commit -qm B --allow-empty
$out = & (CleanLine 'ls-remote --exit-code')
Check 'cleanup baseline: no remote branch, the default branch' "$out|$(git -C $r rev-parse HEAD)" "BASELINE: origin/master|$a"
$s = $a; Set-Content "$r\a.txt" step; git -C $r add -A; Set-Content "$r\u.txt" x; git -C $r commit -qm step; New-Item -ItemType Directory "$r\n" | Out-Null; Set-Content "$r\n\u.txt" x
& (CleanLine 'reset --hard $s')
Check 'cleanup revert: committed and untracked changes gone, ignored files kept' "$(git -C $r rev-parse HEAD)|$(git -C $r status --porcelain)|$(Get-Content "$r\logs\keep.txt")" "$a||changed"
Set-Content "$r\a.txt" kept; Set-Content "$r\added.txt" x; git -C $r add -A; git -C $r commit -qm kept
& (CleanLine 'revert all')
Check 'cleanup after fails: the pushed branch is back to the default tree, history kept' "$(git -C $r diff --name-only $a origin/issue-7)|$(git -C $r rev-list --count "$a..origin/issue-7")|$(git -C $r status --porcelain)" '|2|'
Set-Content "$r\a.txt" again; git -C $r commit -qam again; git -C $r remote set-url origin "$cl\none"
$e = try { & (CleanLine 'revert all'); 'no throw' } catch { "$_" }; git -C $r remote set-url origin "$cl\origin"
Check 'cleanup after fails: a revert that does not reach origin throws' $e 'revert not on origin/issue-7'

# step 5's decisions through its own commands; the test X fails on "bad" in a.txt or the ignored logs/keep.txt, "litter" makes it write a file, "stage" stage a change to .ai/checks.sh
function X { $c = Get-Content "$r\a.txt"; if ($c -eq 'litter') { Set-Content "$r\out.txt" x }; if ($c -eq 'stage') { New-Item -ItemType Directory "$r\.ai" -Force | Out-Null; Set-Content "$r\.ai\checks.sh" 'exit 0'; git -C $r add .ai }; @("$r\a.txt", "$r\logs\keep.txt" | Where-Object { (Get-Content $_) -eq 'bad' } | ForEach-Object { "FAIL $_" })[0] }
function Step([scriptblock]$change) {
    $s = git -C $r rev-parse HEAD; & $change; & (CleanLine 'reset --soft $s')
    & (CleanLine 'diff --cached --quiet $s'); if (-not $LASTEXITCODE) { & (CleanLine 'reset --hard $s') | Out-Null; return 'skipped' }
    $i = & (CleanLine 'git -C W write-tree'); & (CleanLine '-- .ai/checks.sh'); $f = if ($LASTEXITCODE) { 'FAIL checks changed' } else { X }
    if (-not $f) { & (CleanLine 'git -C W diff --quiet'); if ($LASTEXITCODE -or (git -C $r status --porcelain) -match '^\?\?' -or (git -C $r rev-parse HEAD) -ne $s -or (& (CleanLine 'git -C W write-tree')) -ne $i) { $f = 'FAIL left behind' } }
    if (-not $f) { git -C $r commit -qm step; return 'kept' }
    & (CleanLine 'reset --hard $s') | Out-Null; $again = X; "$(if ($again) { 'stopped' } else { 'reverted' }): $f|$(git -C $r rev-parse HEAD)|$(git -C $r status --porcelain)" -replace [regex]::Escape($s), 'S'
}
Set-Content "$r\logs\keep.txt" ok
Check 'cleanup loop: a passing step is kept' (Step { Set-Content "$r\a.txt" fine }) 'kept'
Check 'cleanup loop: no change is skipped' (Step { }) 'skipped'
Check 'cleanup loop: a step that fails the tests is reverted, tests pass again' (Step { Set-Content "$r\a.txt" bad; Set-Content "$r\new.txt" x }) "reverted: FAIL $r\a.txt|S|"
Check 'cleanup loop: a step that changes .ai/checks.sh is reverted' (Step { New-Item -ItemType Directory "$r\.ai" -Force | Out-Null; Set-Content "$r\.ai\checks.sh" 'exit 0' }) 'reverted: FAIL checks changed|S|'
Check 'cleanup loop: tests that stage a change (to .ai/checks.sh) fail the step' (Step { Set-Content "$r\a.txt" stage }) 'reverted: FAIL left behind|S|'
Check 'cleanup loop: tests that leave a file behind fail the step' (Step { Set-Content "$r\a.txt" litter }) 'reverted: FAIL left behind|S|'
Check 'cleanup loop: still failing after the revert (ignored input changed) stops' (Step { Set-Content "$r\a.txt" bad; Set-Content "$r\logs\keep.txt" bad }) "stopped: FAIL $r\a.txt|S|"
$ErrorActionPreference = $prev
Remove-Item $cl -Recurse -Force

# --- markdown: no control character but a leading tab, LF and CR-LF (#67: a tool turned \t, \a, \r into them) ---
$ctrl = '(?m)^\t*[^\t\r\n]+\t|[\x00-\x08\x0B\x0C\x0E-\x1F\x7F]|\r(?!\n)'
Check 'markdown: the pattern takes tab mid-line, BEL, stray CR and leaves leading tab, LF, CR-LF' ((@("a`tb", "a`ab", "a`rb", "`tx`r`ny`n") | ForEach-Object { $_ -match $ctrl }) -join ',') 'True,True,True,False'
Check 'markdown: no control character in any .md of the repo' (@(git -C $root ls-files -co --exclude-standard '*.md' | Where-Object { (Test-Path (Join-Path $root $_)) -and [IO.File]::ReadAllText((Join-Path $root $_)) -match $ctrl }) -join ',') ''

# --- budget: v1 sank under rules, hooks and bulk. Raise a number only with the owner's yes. ---
Check 'budget: at most 8 hard rules' (@((Get-Content (Join-Path $root 'prompts\rules.md')) -match '^- ').Count -le 8) $true
Check 'budget: at most 3 hooks' ([regex]::Matches((Get-Content -Raw (Join-Path $root 'hooks\hooks.json')), '"matcher"').Count -le 3) $true
Check 'budget: scripts and prompts at most 1000 lines' (@(Get-ChildItem "$root\scripts", "$root\prompts" -File | Get-Content).Count -le 1000) $true

} finally { Remove-Item $env:LOCALAPPDATA -Recurse -Force -ErrorAction SilentlyContinue; $env:LOCALAPPDATA = $ownerLa }
if ($fail) { Write-Host "$fail failed"; exit 1 } else { Write-Host 'all passed' }
