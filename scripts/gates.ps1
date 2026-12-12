# Script-enforced gates, dot-sourced by run.ps1 (uses its $Repo, $default, $TimeoutMin and functions).
# gh JSON; a failed gh throws instead of reading as "nothing there". The reset covers a gh that sets no exit code (test fakes).
function Read-Gh([scriptblock]$cmd) {
    $global:LASTEXITCODE = 0; $out = & $cmd
    if ($LASTEXITCODE) { throw "gh failed (exit $LASTEXITCODE): $("$cmd".Trim())" }
    $out | ConvertFrom-Json
}
# Value under a "### Name" heading of an issue-form body ('' if absent or left empty).
function Get-BodyField([string]$body, [string]$name) {
    $m = [regex]::Match($body, "(?im)^###\s*$name[^\r\n]*\r?\n+\s*([^\r\n#][^\r\n]*)")
    if ($m.Success -and $m.Groups[1].Value -notmatch '^_No response_') { $m.Groups[1].Value.Trim() } else { '' }
}
# -Milestone matches the number, the full title, or its leading code: "M13" finds "M13: Balance", not "M13.1" or "M130".
function Get-MsPattern([string]$milestone) { '^' + [regex]::Escape($milestone) + '(?![\w.])' }
# Numbers after "Depends on" / "Blocked by", or in the issue form's "### Depends on" field ("#12 #15").
function Get-DependsOn([string]$body) { foreach ($m in [regex]::Matches($body, '(?i)(?:depends on|blocked by)[:\s]*((?:#\d+[\s,]*)+)')) { foreach ($d in [regex]::Matches($m.Groups[1].Value, '#(\d+)')) { [int]$d.Groups[1].Value } } }
# Issue lint: without acceptance criteria nobody can tell when the issue is done.
function Test-HasCriteria([string]$body) {
    ($body -match '(?m)^\s*[-*] \[[ xX]\]') -or [bool](Get-BodyField $body 'Acceptance criteria') -or
        ($body -match '(?im)^\**acceptance criteria\**:?\s*\r?\n+\s*\S')
}
# Counted from the issues themselves: the milestone's open_issues/closed_issues go stale when issues move.
function Test-MilestoneDone([int]$number) {
    $states = @(gh issue list --state all --milestone $number --limit 1000 --json state -q '.[].state')
    ($states -contains 'CLOSED') -and ($states -notcontains 'OPEN')
}
# Checks gate: run the project's .ai/checks.sh on the PR branch. Returns '' on pass (or when the project has no such file), else the failure text. A PR that edits the gate itself fails it,
# because otherwise an agent could make its own checks pass by weakening them.
function Invoke-Checks([int]$issue, [string]$log) {
    git fetch origin --quiet
    cmd /c "git cat-file -e origin/${default}:.ai/checks.sh 2>nul"
    if ($LASTEXITCODE -ne 0) { return '' }
    $null = git checkout -q "issue-$issue"; if ($LASTEXITCODE -eq 0) { $null = git pull -q --ff-only }
    if ($LASTEXITCODE -ne 0) { return "Cannot check out issue-$issue at its latest commit." }
    if (git diff --name-only "origin/$default...HEAD" -- .ai/checks.sh) {
        return 'This PR changes `.ai/checks.sh`. Only the owner changes the checks; revert that file.'
    }
    # Git's own bash, not WSL's, which is what a bare "bash" finds first on Windows.
    $bash = Join-Path (Split-Path (Split-Path (Get-Command git).Source)) 'bin\bash.exe'
    if (-not (Test-Path $bash)) { $bash = 'bash' }
    $code = Invoke-Agent "`"$bash`" .ai/checks.sh" '' $log ($TimeoutMin * 60) $Repo 'RUNNING PROJECT CHECKS'
    Say "PROJECT CHECKS DONE: $(if ($code -eq 0) { 'PASSED' } else { 'FAILED' })"
    if ($code -eq 0) { return '' }
    "Project checks (.ai/checks.sh) failed with exit code $code. Output tail:`n`n" + (Get-LogTail $log 4000)
}
# `gh pr checks` names no test, so read what the CI runs printed, and mark each `check:` item passed or not.
function Set-CheckResults($items, [string]$log, [string]$head) {
    $checks = @($items | Where-Object { $_.ref -like 'check:*' })
    $ran = if ($checks) { (Get-LogTail $log 100000000) + "`n" + ((gh run list --commit $head --json databaseId -q '.[].databaseId' | ForEach-Object { gh run view $_ --log }) -join "`n") }
    foreach ($c in $checks) { $c.passed = Test-CheckPassed $c.ref.Substring(6).Trim() $ran }
}
# Checks, then CI, if the repo has any. Returns @{ fail; timeout }: fail is the finding, or the "did not finish" text on a timeout.
function Invoke-CheckGate([int]$issue, [int]$pr, [string]$base, [int]$round) {
    $b = gh pr view $pr --json baseRefName -q .baseRefName; $fail = if ($b -ne $default) { "PR #$pr targets '$b', not '$default'. Retarget it: gh pr edit $pr --base $default" } else { Invoke-Checks $issue "$base-checks$round.log" }
    if ($fail) { return @{ fail = $fail } }
    Start-Sleep -Seconds 20
    $code = Invoke-Agent "gh pr checks $pr --watch" '' "$base-ci$round.log" ($TimeoutMin * 60) $Repo 'WAITING FOR CI'
    if ($code -eq -1) { return @{ fail = "CI for PR #$pr did not finish in $TimeoutMin min."; timeout = $true } }
    $ci = Get-LogTail "$base-ci$round.log"
    if ($code -ne 0 -and $ci -notmatch 'no checks reported') { $fail = "CI checks failed:`n$ci" }
    Say "CI DONE: $(if ($fail) { 'FAILED' } else { 'PASSED' })"
    @{ fail = $fail }
}
# Step off whatever branch a session left behind, onto the latest default branch. Detached, because a branch can be checked out in only one worktree and the owner's folder may hold the default branch.
function Leave-Branch {
    git checkout -q --detach "origin/$default"
    if ($LASTEXITCODE -ne 0) { throw "Cannot check out origin/$default in $Repo" }
}
# Why the checkout is not the commit about to be merged ('' if it is), so checks never judge a tree that is not that commit.
function Get-HeadProblem([int]$issue, [string]$head) {
    $null = git fetch origin --quiet; $a = $LASTEXITCODE; $null = git checkout -q "issue-$issue"; $b = $LASTEXITCODE; $null = git pull -q --ff-only
    if ($a -or $b -or $LASTEXITCODE) { return "Cannot check out issue-$issue at its latest commit." }
    if ((git rev-parse HEAD) -ne $head) { return "The checkout of issue-$issue is not the PR head $head." }
    if (git status --porcelain) { return "The tree of issue-$issue has uncommitted or untracked files, so the checks would not judge $head." }
    ''
}
# The gate a session calls before a merge, with no owner handoff. Returns @{ word; text }, word: passed | merged | failed | timeout | evidence. With -Merge, evidence is reviewed here, as in the runner (codex and agy, claude last), on the head it merges.
function Invoke-MergeGate([int]$issue, [int]$pr, [string]$base, [switch]$Merge) {
    $head = gh pr view $pr --json headRefOid -q .headRefOid; $bad = $LASTEXITCODE
    $body = (gh pr view $pr --json body -q .body) -join "`n"; $bad += $LASTEXITCODE
    $out = @("HEAD: $head"); $end = { param($word, $text) @{ word = $word; text = (@($out) + $text) -join "`n" } }
    if ($bad -or -not $head) { return & $end 'failed' 'GitHub did not answer for the PR or the issue.' }
    if ($p = Get-HeadProblem $issue $head) { return & $end 'failed' $p }
    $g = Invoke-CheckGate $issue $pr $base 1
    if ($g.fail) { return & $end $(if ($g.timeout) { 'timeout' } else { 'failed' }) $g.fail }
    if (Test-VisualRequired "$base-triage.log" $body) {
        $e = Get-Evidence $issue $pr "$base-evidence"
        if ($e.park -or $e.reject) { return & $end 'evidence' "$($e.park)$($e.reject)" }
        if ($e.head -ne $head) { return & $end 'failed' "The PR moved to $($e.head); run the gate again." }
        Set-CheckResults $e.items "$base-checks1.log" $head
        if ($c = @($e.items | Where-Object { $_.ref -like 'check:*' -and -not $_.passed })) { return & $end 'evidence' "The CI run does not report as passed: $($c.ref -join ', ')" }
        $out += "EVIDENCE: $base-evidence"; $out += $e.items | ForEach-Object { "$($_.n). $($_.ref) [$($_.kind)] $($_.criterion): $($_.files -join ' ')" }
        if ($Merge) {
            $t = Read-Gh { gh issue view $issue --json title,body }   # no jq filter with quotes: Windows PowerShell 5.1 strips them from a native command line
            $v = Get-VisualReview $e.items "$base-evidence" "$($t.title)`n`n$($t.body)" "$base-visual"
            if ($v.park -or $v.findings -or -not @($v.results | Where-Object { $_.verdict -eq 'accept' })) { return & $end 'evidence' "Visual review did not accept the evidence:`n$($v.findings)$($v.park)" }
        }
    }
    if (-not $Merge) { return & $end 'passed' '' }
    Leave-Branch   # step off the PR branch so it can be deleted
    gh pr merge $pr --squash --delete-branch --match-head-commit $head | Out-Null
    if ($LASTEXITCODE -eq 0) { & $end 'merged' '' } else { & $end 'failed' 'GitHub refused the merge (conflict or branch protection).' }
}
