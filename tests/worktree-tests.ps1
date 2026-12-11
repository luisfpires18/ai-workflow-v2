# Worktrees, locks and resume against a throwaway local repo: no GitHub, no agents. Dot-sourced by run-tests.ps1 (uses Check, $scripts).
. (Join-Path $scripts 'lib.ps1'); . (Join-Path $scripts 'review.ps1'); . (Join-Path $scripts 'gates.ps1'); . (Join-Path $scripts 'evidence.ps1'); . (Join-Path $scripts 'worktree.ps1')
$wt = Join-Path $env:TEMP "wf-wt-$PID"; New-Item -ItemType Directory -Force $wt | Out-Null; Push-Location $wt; $wt = (Get-Location).Path; Pop-Location; $logDir = "$wt\logs"; $source = "$wt\w$PID"; $default = 'master'; $Repo = ''
New-Item -ItemType Directory -Force $logDir | Out-Null
cmd /c "git init -q --bare -b master `"$wt\origin.git`" 2>nul & git clone -q `"$wt\origin.git`" `"$source`" 2>nul"
cmd /c "cd /d `"$source`" & git config user.name t & git config user.email t@t & git commit -q --allow-empty -m base 2>nul & git push -q -u origin master 2>nul"
function G([string]$dir, [string]$cmd) { cmd /c "git -C `"$dir`" $cmd 2>nul" }
function Start-Holder([string]$body, [string]$ready) {   # a second PowerShell that takes locks and stays alive; returns its process once $ready exists
    $f = "$wt\holder-$([guid]::NewGuid().ToString('N')).ps1"
    Set-Content $f ". '$scripts\lib.ps1'; . '$scripts\gates.ps1'; . '$scripts\worktree.ps1'; `$source = '$source'; `$default = 'master'; `$logDir = '$logDir'`n$body`nSet-Content '$ready' 1; Start-Sleep 120"
    $p = Start-Process powershell "-NoProfile -ExecutionPolicy Bypass -File `"$f`"" -PassThru -WindowStyle Hidden
    for ($i = 0; $i -lt 300 -and -not (Test-Path $ready); $i++) { Start-Sleep -Milliseconds 100 }
    $p
}
Push-Location $source

# --- a release starts the metrics ingest, and never depends on it ---
$rp = "$env:LOCALAPPDATA\ai-analysis\record.py"; $calls = "$wt\calls.txt"; New-Item -ItemType Directory -Force (Split-Path $rp) | Out-Null
Set-Content $rp "import os, sys; open(r'$calls', 'a').write(' '.join(sys.argv[1:] + [os.getcwd()]) + '\n')"
Exit-Worktree (Lock-Work 'issue-3'); for ($i = 0; $i -lt 100 -and -not (Test-Path $calls); $i++) { Start-Sleep -Milliseconds 100 }
Check 'metrics: a release starts an ingest in the recorder''s folder and frees the lock' "$(Get-Content $calls)|$($null -ne ($l = Lock-Work 'issue-3'))" "ingest $(Split-Path $rp)|True"; Unlock-Work $l
Remove-Item $calls; $held = Lock-Work 'issue-3'; $oldPath = $env:PATH; $env:PATH = Split-Path (Get-Command git).Source; Exit-Worktree $held; $env:PATH = $oldPath
$l = Lock-Work 'issue-3'; Start-Sleep 5
Check 'metrics: without python the lock is still freed, and nothing runs' "$($null -ne $l)|$(Test-Path $calls)" 'True|False'; Unlock-Work $l
Remove-Item (Split-Path $rp) -Recurse -Force
# --- lock contention and stale lock ---
$a = Lock-Work 'issue-5'; $b = Lock-Work 'issue-5'; $c = Lock-Work 'issue-6'
Check 'lock: a second holder of the same issue is refused' "$($null -eq $b)" 'True'
Check 'lock: another issue is free' "$($null -ne $c)" 'True'
Unlock-Work $a; Unlock-Work $c
$a = Lock-Work 'issue-5'
Check 'lock: released cleanly, it opens again without a takeover message' "$($null -ne $a)" 'True'
Unlock-Work $a
$h = Start-Holder "`$l = Lock-Work 'issue-7'" "$wt\ready7"
Check 'lock: held by another process, refused' "$($null -eq (Lock-Work 'issue-7'))" 'True'
taskkill /F /T /PID $h.Id | Out-Null; $h.WaitForExit()
$out = Lock-Work 'issue-7' 6>&1
Check 'lock: a dead session''s lock is taken over, naming its pid' ((@($out | Where-Object { $_ -is [string] -or $_ -is [Management.Automation.InformationRecord] }) -join ' ') -match "TOOK OVER THE LOCK OF DEAD SESSION $($h.Id)") $true
Check 'lock: and the lock is held again' "$($null -eq (Lock-Work 'issue-7'))" 'True'
Unlock-Work ($out | Where-Object { $_ -is [IO.FileStream] })

# --- a new issue starts on its own branch, an interrupted one continues ---
$lock = Lock-Work 'issue-13'
Check 'enter: a new issue' (Enter-Worktree 'issue-13') ''
Check 'enter: in its own folder, on its own branch, from the default branch' "$((Get-Location).Path -eq "$source-issue-13")|$(git symbolic-ref --short HEAD)|$(git rev-parse HEAD)" "True|issue-13|$(G $source 'rev-parse origin/master')"
Check 'enter: no upstream yet' "$(G "$source-issue-13" 'rev-parse --abbrev-ref issue-13@{u}')" ''
Set-Content g.txt 'work'; $stashes = @(G $source 'stash list').Count
Pop-Location   # the session dies here: no Exit-Worktree
Check 'resume: enter again' (Enter-Worktree 'issue-13') ''
Check 'resume: the leftover is committed to the issue branch and the file is there' "$(git symbolic-ref --short HEAD)|$(git log -1 --format=%s)|$(Test-Path g.txt)|$(@(G $source 'stash list').Count)" "issue-13|runner: leftover of an interrupted session|True|$stashes"
Exit-Worktree $lock
Check 'exit: the folder is gone, the work is on the branch, back in the owner folder' "$(Test-Path "$source-issue-13")|$(G $source 'log -1 --format=%s issue-13')|$((Get-Location).Path -eq $source)" 'False|runner: leftover of an interrupted session|True'
Check 'exit: the lock is released' "$($null -ne ($l = Lock-Work 'issue-13'))" 'True'; Unlock-Work $l
Check 'resume: the branch is pushed work-in-progress source for a later run' (Enter-Worktree 'issue-13') ''
$lock = Lock-Work 'issue-13'; Exit-Worktree $lock

# --- a leftover that cannot be committed parks the issue and keeps the folder ---
Check 'enter: another issue' (Enter-Worktree 'issue-12') ''
Set-Content g.txt 'work'; Pop-Location
New-Item -ItemType Directory "$wt\hooks" | Out-Null; [IO.File]::WriteAllText("$wt\hooks\pre-commit", "#!/bin/sh`nexit 1`n"); G $source "config core.hooksPath `"$($wt -replace '\\','/')/hooks`""
Check 'resume: leftover not saved is a park reason' ((Enter-Worktree 'issue-12') -match 'LEFTOVER NOT SAVED') $true
$lock = Lock-Work 'issue-12'; Exit-Worktree $lock
Check 'exit: the folder with the unsaved file is kept' "$(Test-Path "$source-issue-12\g.txt")" 'True'
G $source 'config --unset core.hooksPath'
Check 'resume: without the hook it is committed' "$(Enter-Worktree 'issue-12')|$(git log -1 --format=%s)" '|runner: leftover of an interrupted session'
$lock = Lock-Work 'issue-12'; Exit-Worktree $lock

# --- a milestone close-out stays detached and keeps dirty work ---
Check 'enter: a milestone' (Enter-Worktree 'milestone-1') ''
Check 'enter: detached' "$(git symbolic-ref -q --short HEAD)" ''
Set-Content m.txt 'x'; $lock = Lock-Work 'milestone-1'; Exit-Worktree $lock
Check 'exit: dirty detached folder is kept' "$(Test-Path "$source-milestone-1\m.txt")" 'True'

# --- work lands on dev when origin has it, else on the default branch ---
function gh { $global:LASTEXITCODE = 0; 'master' }
G $source 'push -q origin HEAD:refs/heads/feature/dev'
Check 'target: no dev, the default branch, a feature/dev branch is not it' (Get-Target) 'master'
G $source 'commit -q --allow-empty -m ahead'; G $source 'push -q origin HEAD:refs/heads/master'; G $source 'reset -q --hard HEAD~1'
$default = Get-Target; $lock = Lock-Work 'issue-90'
Check 'enter: without dev, the issue branch starts from origin/<default>, not the local one' "$(Enter-Worktree 'issue-90')|$(git symbolic-ref --short HEAD)|$(git rev-parse HEAD)|$((git rev-parse HEAD) -ne (git rev-parse master))" "|issue-90|$(G $source 'rev-parse origin/master')|True"
Exit-Worktree $lock
G $source 'commit -q --allow-empty -m d'; G $source 'push -q origin HEAD:refs/heads/dev'; G $source 'reset -q --hard HEAD~1'; G $source 'fetch -q origin'
Check 'target: dev on origin' (Get-Target) 'dev'
$default = Get-Target; $lock = Lock-Work 'issue-91'
Check 'enter: with dev on origin, the issue branch starts from origin/dev' "$(Enter-Worktree 'issue-91')|$(git symbolic-ref --short HEAD)|$(git rev-parse HEAD)|$((git rev-parse HEAD) -ne (git rev-parse origin/master))" "|issue-91|$(G $source 'rev-parse origin/dev')|True"
Exit-Worktree $lock
G $source 'push -q origin --delete dev feature/dev'; $default = 'master'; Remove-Item function:\gh

# --- Exit before Enter leaves the owner's folder alone ---
G $source 'checkout -q -b issue-20'; Set-Content "$source\u.txt" 'mine'; $head = G $source 'rev-parse HEAD'
$lock = Lock-Work 'issue-20'; Exit-Worktree $lock
Check 'exit before enter: owner folder, branch and file untouched, lock released' "$((Get-Location).Path -eq $source)|$(G $source 'rev-parse --abbrev-ref HEAD')|$(Test-Path "$source\u.txt")|$(G $source 'rev-parse HEAD')|$($null -ne ($l = Lock-Work 'issue-20'))" "True|issue-20|True|$head|True"; Unlock-Work $l
Remove-Item "$source\u.txt"; G $source 'checkout -q master'
G $source 'checkout -q issue-20'
$lock = Lock-Work 'issue-20'; $why = Enter-Worktree 'issue-20'; Exit-Worktree $lock
Check 'enter: a branch checked out in the owner folder parks the issue' ($why -match 'cannot be checked out') $true
foreach ($bad in 'a b', 'a;b', 'a&b', '..\x', 'a/b') { $r = try { Enter-Worktree $bad; 'accepted' } catch { 'refused' }; Check "enter: key '$bad' is refused" $r 'refused' }
G $source 'checkout -q master'

# --- an orphan agent of a dead session is killed ---
$h = Start-Holder "`$l = Lock-Work 'issue-15'; if (-not (Enter-Worktree 'issue-15')) { Invoke-Agent 'ping -n 120 127.0.0.1' '' '$wt\ping.log' 600 `$Repo 'x' }" "$wt\ready15"
for ($i = 0; $i -lt 100 -and -not (Test-Path "$source\.git\worktrees\*\runner-agent.pid"); $i++) { Start-Sleep -Milliseconds 100 }
$pidFile = @(Get-Item "$source\.git\worktrees\*\runner-agent.pid")[0]
$ping = Get-Process -Id ([int](Get-Content $pidFile))
taskkill /F /PID $h.Id | Out-Null; $h.WaitForExit()   # the runner only: its agent lives on
Check 'orphan: the agent outlives its dead runner' "$(-not $ping.HasExited)" 'True'
$lock = Lock-Work 'issue-15'; $out = Enter-Worktree 'issue-15' 6>&1
Check 'orphan: the next session kills it and removes its pid file' "$([bool](@($out) -match 'KILLED THE AGENT'))|$($ping.WaitForExit(5000))|$(Test-Path $pidFile)" 'True|True|False'
Exit-Worktree $lock
$null = Invoke-Agent 'cmd /c echo hi' '' "$wt\hi.log" 30 $source
Check 'agent: a finished agent leaves no pid file' "$(Test-Path "$source\.git\runner-agent.pid")" 'False'
$ps = [PowerShell]::Create(); $null = $ps.AddScript(". '$scripts\lib.ps1'; Invoke-Agent 'ping -n 120 127.0.0.1' '' '$wt\ping2.log' 600 '$source' 'x'")
$async = $ps.BeginInvoke()
for ($i = 0; $i -lt 100 -and -not (Test-Path "$source\.git\runner-agent.pid"); $i++) { Start-Sleep -Milliseconds 100 }
$ping = Get-Process -Id ([int](Get-Content "$source\.git\runner-agent.pid")); $ps.Stop(); $ps.Dispose()
Check 'agent: Ctrl+C kills the agent and removes the pid file' "$($ping.WaitForExit(5000))|$(Test-Path "$source\.git\runner-agent.pid")" 'True|False'

# --- a whole run refuses an issue another session holds, and changes nothing on GitHub ---
New-Item -ItemType Directory "$wt\bin" | Out-Null
Set-Content "$wt\bin\gh.cmd" "@echo off`r`necho %* >> `"$wt\gh.log`"`r`nif `"%1 %2`"==`"repo view`" echo master"
$h = Start-Holder "`$l = Lock-Work 'issue-17'" "$wt\ready17"; $oldPath = $env:PATH; $env:PATH = "$wt\bin;$env:PATH"
$out = powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $scripts 'run.ps1') -Repo $source -Issue 17 2>&1 | Out-String
$env:PATH = $oldPath; taskkill /F /T /PID $h.Id | Out-Null
Check 'run: an issue held by another session is skipped, exit 0, only the default branch was asked of GitHub' "$($out -match 'RUNNING IN ANOTHER SESSION')|$LASTEXITCODE|$(((Get-Content "$wt\gh.log") -join ';').Trim())" 'True|0|repo view --json defaultBranchRef -q .defaultBranchRef.name'
Remove-Item -Recurse -Force (Join-Path $env:LOCALAPPDATA "ai-workflow\logs\w$PID") -ErrorAction SilentlyContinue

# --- Invoke-Issue and Invoke-Closeouts recheck under the lock ---
$wast = [System.Management.Automation.Language.Parser]::ParseFile((Join-Path $scripts 'run.ps1'), [ref]$null, [ref]$null)
foreach ($fn in 'Invoke-Issue', 'Invoke-Closeouts') { Invoke-Expression ($wast.Find({ $args[0] -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $args[0].Name -eq $fn }, $true).Extent.Text) }
$global:runs = 0; $global:calls = @(); $global:info = $null
function Get-Issue { $global:info }; function Invoke-Claude { $global:runs++ }; function gh { $global:calls += "$args" }; function Park { $global:calls += 'park' }
$Only = 0; $closeouts = @{}; $CloseoutRounds = 3; $Milestone = ''
$global:info = [pscustomobject]@{ state = 'CLOSED' }; $lock = Lock-Work 'issue-40'; Invoke-Issue 40 $lock
Check 'recheck: closed issue: no session, nothing changed on GitHub, lock released' "$global:runs|$($global:calls.Count)|$($null -ne ($l = Lock-Work 'issue-40'))" '0|0|True'; Unlock-Work $l
$global:done = $false; $global:report = ''
function gh { if ("$args" -match '^api') { '[{"number":1,"title":"M1"}]' } elseif ("$args" -match '^issue list') { $global:report } }
function Test-MilestoneDone { $global:done }; function Enter-Worktree { '' }
$global:runs = 0; $held = Lock-Work 'milestone-1'; $global:done = $true; Invoke-Closeouts; Unlock-Work $held
Check 'close-out: held by another session, no run' $global:runs 0
$global:done = $false; Invoke-Closeouts
Check 'close-out: not done any more under the lock, no run' $global:runs 0
$global:done = $true; $global:report = 'Milestone report: M1'; Invoke-Closeouts
Check 'close-out: report already filed under the lock, no run' $global:runs 0
$global:report = ''; Invoke-Closeouts
Check 'close-out: done, no report: one run' $global:runs 1
# an implementation that exits 0 with no PR and the issue still open is spooled as a failed run
$ForceSize = 'small'; $tiers = @{ small = @{ prompt = 'implement-issue'; pr = $true; model = 'sonnet'; step = 'I', 'I' } }; $spool = "$env:LOCALAPPDATA\ai-workflow\metrics-spool"
function Exit-Worktree { }; function Get-Prompt { 'p' }; function Invoke-PrLoop { '' }; function Invoke-Claude { $script:mx = @{ id = "impl$PID" } }; function Park { $global:calls += 'park' }
function gh { if ("$args" -match '^pr list') { $global:pr } }; function Get-Issue { $r = $global:info; $global:info = [pscustomobject]@{ state = $global:after }; $r }
foreach ($c in @(@{ pr = '7'; after = 'OPEN'; want = 'True|' }, @{ pr = ''; after = 'CLOSED'; want = 'True|' })) {
    $global:calls = @(); $global:pr = $c.pr; $global:after = $c.after; $global:info = [pscustomobject]@{ state = 'OPEN'; title = 't'; body = '- [ ] works'; milestone = $null }
    Invoke-Issue 41 (Lock-Work 'issue-41')
    Check "metrics: an implementation with PR '$($c.pr)' and the issue $($c.after) counts as ok" "$((Get-Content -Raw "$spool\impl$PID.accept.json" -ErrorAction SilentlyContinue | ConvertFrom-Json).ok)|$($global:calls -join ',')" $c.want
    Remove-Item "$spool\impl$PID.*" -ErrorAction SilentlyContinue
}
# run loop paths: the stub session writes its log line and returns its exit code
function Invoke-PrLoop { $global:calls += 'prloop'; '' }
function Invoke-Claude { param($p, $log, $model) $global:runs++; $global:models += $model; $global:prompts += $p; if ($global:line) { Set-Content $log $global:line }; $global:code }
function gh { if ("$args" -match '^pr list' -and $global:runs -ge $global:prAt) { '7' } }
foreach ($c in @(
        @{ n = 'needs-human: asked again to decide, then the PR step'; line = 'RESULT: needs-human'; code = 0; prAt = 3; want = '3|prloop|sonnet|True' },
        @{ n = 'no result: five on the tier model, then opus until a PR'; line = ''; code = -1; prAt = 8; want = '8|prloop|opus|False' },
        @{ n = 'done run with a PR reaches the PR step'; line = 'RESULT: done'; code = 0; prAt = 2; want = '2|prloop||False' })) {   # runs: one triage, then the implementation
    $global:runs = 0; $global:calls = @(); $global:models = @(); $global:prompts = @(); $global:prAt = $c.prAt; $global:line = $c.line; $global:code = $c.code; $global:after = 'OPEN'
    $global:info = [pscustomobject]@{ state = 'OPEN'; title = 't'; body = '- [ ] works'; milestone = $null }
    Invoke-Issue 42 (Lock-Work 'issue-42')
    Check "run loop: $($c.n)" "$global:runs|$($global:calls -join ',')|$(if ($global:runs -gt 2) { $global:models[-1] })|$($global:prompts[-1] -match 'No human will answer')" $c.want
    Remove-Item "$spool\impl$PID.*" -ErrorAction SilentlyContinue
}
$script:mx = $null; $ForceSize = ''; Remove-Item function:Exit-Worktree, function:Get-Prompt, function:Invoke-PrLoop
Remove-Item function:gh, function:Get-Issue, function:Invoke-Claude, function:Park, function:Test-MilestoneDone, function:Enter-Worktree

# --- claim: a Claude session (a fake claude.exe running a driver) holds an issue until it releases it or dies ---
New-Item -ItemType Directory "$wt\fake" | Out-Null; Copy-Item "$env:SystemRoot\System32\cmd.exe" "$wt\fake\claude.exe"
Set-Content "$wt\driver.ps1" 'param($d); while ($true) { foreach ($f in Get-ChildItem $d -Filter *.cmd) { $n = "$d\$($f.BaseName)"; if (-not (Test-Path "$n.done")) { $o = cmd /c "`"$($f.FullName)`" 2>&1" | Out-String; Set-Content "$n.out" $o; Set-Content "$n.code" $LASTEXITCODE; Set-Content "$n.done" 1 } }; Start-Sleep -Milliseconds 200 }'   # each command's output goes through a pipe, as in a tool call
function New-Session { $d = "$wt\s$([guid]::NewGuid().ToString('N').Substring(0, 6))"; New-Item -ItemType Directory $d | Out-Null
    [pscustomobject]@{ Dir = $d; N = 0; Proc = Start-Process "$wt\fake\claude.exe" "/d /c powershell -NoProfile -ExecutionPolicy Bypass -File `"$wt\driver.ps1`" `"$d`"" -WindowStyle Hidden -PassThru } }
function Invoke-InSession($s, [string]$cmd) { $s.N++; $n = "$($s.Dir)\$($s.N)"; Set-Content "$n.cmd" "cd /d `"$source`"`r`n$cmd" -Encoding ASCII
    for ($i = 0; $i -lt 1500 -and -not (Test-Path "$n.done"); $i++) { Start-Sleep -Milliseconds 100 }; "$(Get-Content -Raw "$n.out")|$((Get-Content "$n.code") -join '')" }
function Invoke-Claim($s, [int]$n, [string]$flag = '') { Invoke-InSession $s "powershell -NoProfile -ExecutionPolicy Bypass -File `"$scripts\claim.ps1`" -Issue $n $flag" }
function Get-Holder([int]$n) { $f = @(Get-Item "$source\.git\worktrees\*\runner-claim" -EA 0) | Where-Object { (Get-Content $_.FullName) -match "^\d+@\d+ \d+@\d+ .*claim-issue-$n-" }; if ($f) { [int](((Get-Content $f[0].FullName) -split '@')[0]) } }
function Test-Free([int]$n) { $l = Lock-Work "issue-$n" 6>$null; Unlock-Work $l; [bool]$l }
$env:PATH = "$wt\bin;$oldPath"; $A = New-Session; $B = New-Session; Remove-Item "$wt\gh.log"
G $source 'push -q origin master:refs/heads/issue-31'
$r = Invoke-Claim $A 30; $hp = Get-Holder 30; Start-Sleep 3
Check 'claim: prints the worktree, exit 0, on its branch, lock held, holder alive after the command returned' "$($r -match [regex]::Escape("WORKTREE: $source-issue-30"))|$($r -match '\|0\s*$')|$(G "$source-issue-30" 'rev-parse --abbrev-ref HEAD')|$(Test-Free 30)|$([bool](Get-Process -Id $hp -EA 0))" 'True|True|issue-30|False|True'
# git warns on stderr while it commits an LF file under autocrlf: that must not stop the release
$ghLines = @(Get-Content "$wt\gh.log").Count; G $source 'config core.autocrlf true'; [IO.File]::WriteAllText("$source-issue-30\keep.txt", "x`n"); $head = G "$source-issue-30" 'rev-parse HEAD'
$r = Invoke-Claim $B 30
Check 'claim: a second claim says so, exit 0, and changes nothing' "$($r -match 'RUNNING IN ANOTHER SESSION')|$($r -match '\|0\s*$')|$(@(Get-Content "$wt\gh.log").Count)|$(G "$source-issue-30" 'rev-parse HEAD')|$(Get-Holder 30)" "True|True|$ghLines|$head|$hp"
$r = Invoke-Claim $B 30 '-Release'
Check 'release: another Claude session cannot release it' "$($r -match 'HELD BY ANOTHER CLAUDE SESSION')|$($r -match '\|1\s*$')|$(Test-Path "$source-issue-30")|$([bool](Get-Process -Id $hp -EA 0))" 'True|True|True|True'
$r = Invoke-Claim $A 30 '-Release'
G $source 'config --unset core.autocrlf'; Check 'release: leftover committed to the issue branch, folder gone, lock free' "$($r -match '#30 RELEASED')|$($r -match '\|0\s*$')|$(Test-Path "$source-issue-30")|$(G $source 'show issue-30:keep.txt')|$(Test-Free 30)|$($null -eq (Get-Process -Id $hp -EA 0))" 'True|True|False|x|True|True'
$r = Invoke-Claim $A 31
Check 'claim: resumes from the remote branch' "$(G "$source-issue-31" 'rev-parse HEAD')" (G $source 'rev-parse origin/issue-31')
$null = Invoke-Claim $A 31 '-Release'
# the holder dies: another claim takes over and kills the orphan agent; another session may release what a dead holder left
$null = Invoke-Claim $A 33; $hp = Get-Holder 33; $wt33 = Get-GitDir "$source-issue-33"
$ping = Start-Process ping '-n 300 127.0.0.1' -PassThru -WindowStyle Hidden; Set-Content "$wt33\runner-agent.pid" $ping.Id
taskkill /F /PID $hp | Out-Null; Wait-Process -Id $hp -Timeout 5 -EA 0
$r = Invoke-Claim $A 33
Check 'claim: a dead holder is taken over and its agent killed' "$($r -match 'TOOK OVER THE LOCK OF DEAD SESSION')|$($r -match 'KILLED THE AGENT')|$($ping.WaitForExit(5000))|$($r -match "WORKTREE: $([regex]::Escape("$source-issue-33"))")" 'True|True|True|True'
$hp = Get-Holder 33; Set-Content "$source-issue-33\dead.txt" 'x'; taskkill /F /PID $hp | Out-Null; Wait-Process -Id $hp -Timeout 5 -EA 0
$r = Invoke-Claim $B 33 '-Release'
Check 'release: after a dead holder, any session recovers it' "$($r -match '#33 RELEASED')|$(Test-Path "$source-issue-33")|$(G $source 'show issue-33:dead.txt')|$(Test-Free 33)" 'True|False|x|True'
# the session dies: its holder commits, frees the lock and stops the agent chain
$null = Invoke-Claim $A 34; $hp = Get-Holder 34; Set-Content "$source-issue-34\s.txt" 'x'; $g34 = Get-GitDir "$source-issue-34"
$ping = Start-Process ping '-n 300 127.0.0.1' -PassThru -WindowStyle Hidden; Set-Content "$g34\runner-launcher.pid" $ping.Id
taskkill /F /T /PID $A.Proc.Id | Out-Null; Wait-Process -Id $hp -Timeout 15 -EA 0; $gone = -not (Get-Process -Id $hp -EA 0)
Check 'session death: holder exits, leftover on the branch, folder gone, lock free, launcher stopped' "$gone|$(Test-Path "$source-issue-34")|$(G $source 'show issue-34:s.txt')|$(Test-Free 34)|$($ping.WaitForExit(5000))" 'True|False|x|True|True'
$A = New-Session
# a launcher of another folder kind is left alone; the owner's own lock is never signalled
$h = Start-Holder "`$l = Lock-Work 'issue-41'" "$wt\ready41"
$r = Invoke-Claim $A 41 '-Release'
Check 'release: a lock that is not a claim is not signalled' "$($r -match 'RUNNING IN ANOTHER SESSION, NOT RELEASED')|$($r -match '\|1\s*$')|$(-not $h.HasExited)|$(-not (Test-Free 41))" 'True|True|True|True'
taskkill /F /T /PID $h.Id | Out-Null
# work that cannot be committed keeps the folder, and so does a branch that is not the issue's
$null = Invoke-Claim $A 38; Set-Content "$source-issue-38\u.txt" 'x'; G $source "config core.hooksPath `"$($wt -replace '\\','/')/hooks`""
$r = Invoke-Claim $A 38 '-Release'; G $source 'config --unset core.hooksPath'
Check 'release: uncommitted work keeps the folder and says so' "$($r -match 'WORKTREE KEPT, IT HOLDS UNCOMMITTED WORK')|$(Test-Path "$source-issue-38\u.txt")|$(Test-Free 38)" 'True|True|True'
$null = Invoke-Claim $A 42; G "$source-issue-42" 'checkout -q -b issue-43'; Set-Content "$source-issue-42\x.txt" 'x'; $b43 = G $source 'rev-parse issue-43'
$r = Invoke-Claim $A 42 '-Release'
Check 'release: on another branch the folder is kept and nothing is committed' "$($r -match "WORKTREE KEPT, IT IS ON 'issue-43', NOT issue-42")|$(Test-Path "$source-issue-42\x.txt")|$(G $source 'rev-parse issue-43')|$(Test-Free 42)" "True|True|$b43|True"
# after the merge the gate leaves the folder detached at the default branch: nothing is lost, so release removes it
$null = Invoke-Claim $A 45; G "$source-issue-45" 'checkout -q --detach origin/master'
$r = Invoke-Claim $A 45 '-Release'
Check 'release: detached at the default branch, the folder is removed' "$($r -match '#45 RELEASED')|$(Test-Path "$source-issue-45")|$(Test-Free 45)" 'True|False|True'
$r = Invoke-Claim $A 42
Check 'claim: a dirty folder on another branch is not claimed' "$($r -match "DIRTY ON 'issue-43'")|$($r -match '\|1\s*$')|$(G $source 'rev-parse issue-43')|$(Test-Free 42)" "True|True|$b43|True"
# a claim that never prints WORKTREE: is killed and holds nothing
$ast = [System.Management.Automation.Language.Parser]::ParseFile((Join-Path $scripts 'claim.ps1'), [ref]$null, [ref]$null)
Invoke-Expression ($ast.Find({ $args[0] -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $args[0].Name -eq 'Wait-Claim' }, $true).Extent.Text)
$Issue = 44; Set-Content "$wt\slow.log" 'x'; $slow = Start-Process powershell '-NoProfile -Command Start-Sleep 600' -PassThru -WindowStyle Hidden; $null = $slow.Handle
Check 'claim: a holder that is too slow is killed, nothing held' "$((Wait-Claim $slow "$wt\slow.log" 2) 6>&1 | Select-Object -Last 1)|$($slow.HasExited)" "1|True"
$env:PATH = $oldPath; foreach ($x in $A, $B) { taskkill /F /T /PID $x.Proc.Id | Out-Null }
Remove-Item -Recurse -Force (Join-Path $env:LOCALAPPDATA "ai-workflow\logs\w$PID") -ErrorAction SilentlyContinue

Pop-Location
Get-ChildItem $wt -Directory | Where-Object Name -like "w$PID-*" | ForEach-Object { G $source "worktree remove --force `"$($_.FullName)`"" }
Remove-Item -Recurse -Force $wt -ErrorAction SilentlyContinue
$Repo = ''
