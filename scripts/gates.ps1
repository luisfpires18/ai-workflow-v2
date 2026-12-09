# Script-enforced gates, dot-sourced by run.ps1 (uses its $Repo, $default, $TimeoutMin and functions).
# Value under a "### Name" heading of an issue-form body ('' if absent or left empty).
function Get-BodyField([string]$body, [string]$name) {
    $m = [regex]::Match($body, "(?im)^###\s*$name[^\r\n]*\r?\n+\s*([^\r\n#][^\r\n]*)")
    if ($m.Success -and $m.Groups[1].Value -notmatch '^_No response_') { $m.Groups[1].Value.Trim() } else { '' }
}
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
# Checks gate: run the project's .ai/checks.sh on the PR branch. Returns '' on pass (or when the
# project has no such file), else the failure text. A PR that edits the gate itself fails it,
# because otherwise an agent could make its own checks pass by weakening them.
function Invoke-Checks([int]$issue, [string]$log) {
    git fetch origin --quiet
    cmd /c "git cat-file -e origin/${default}:.ai/checks.sh 2>nul"
    if ($LASTEXITCODE -ne 0) { return '' }
    git checkout "issue-$issue" | Out-Null
    git pull --ff-only | Out-Null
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
# The visual gate. Returns @{ park; findings; by }, all empty when the PR needs no evidence. Posts what happened on the PR.
function Invoke-VisualGate([int]$issue, [int]$pr, [string[]]$labels, [string]$issueText, [string]$base, [int]$round, [switch]$Final) {
    if (-not (Test-VisualRequired $labels "$base-triage.log" (gh pr view $pr --json body | ConvertFrom-Json).body)) { return @{} }
    $e = Get-Evidence $issue $pr "$base-evidence$round"
    $v = @{ results = @(); park = $e.park; findings = $e.reject }
    if (-not $e.park -and -not $e.reject) {
        Set-CheckResults $e.items "$base-checks$round.log" $e.head
        $v = Get-VisualReview $e.items "$base-evidence$round" $issueText "$base-visual$round" -Final:$Final
    }
    $text = @("**Visual evidence review, round $round** (head $($e.head))")
    $text += $e.items | ForEach-Object { "$($_.n). ``$($_.ref)`` [$($_.kind)] $($_.criterion) $($_.sha256)" }
    $text += $v.results | ForEach-Object { "- **$($_.name)** ($($_.model)$(if ($_.name -eq 'claude') { ', last resort, reduced independence' })): $($_.verdict) $($_.why)"; $_.seen | ForEach-Object { "  - $_" } }
    $text += $v.findings, $v.park, "Logs: ``$base-*``. Owner checks, not judged here: fun, feel, art direction."
    Set-Content "$base-visual$round.md" $text -Encoding UTF8   # the summary stays with the logs
    gh pr comment $pr --body-file "$base-visual$round.md" | Out-Null
    $v.by = (@($v.results | Where-Object { $_.verdict -eq 'accept' }) | ForEach-Object { "$($_.name) ($($_.model))" }) -join ', '
    $v
}
# Checks, then CI, if the repo has any. Returns @{ fail; timeout }: fail is the finding, or the "did not finish" text on a timeout.
function Invoke-CheckGate([int]$issue, [int]$pr, [string]$base, [int]$round) {
    $fail = Invoke-Checks $issue "$base-checks$round.log"
    if ($fail) { return @{ fail = $fail } }
    Start-Sleep -Seconds 20
    $code = Invoke-Agent "gh pr checks $pr --watch" '' "$base-ci$round.log" ($TimeoutMin * 60) $Repo 'WAITING FOR CI'
    if ($code -eq -1) { return @{ fail = "CI for PR #$pr did not finish in $TimeoutMin min."; timeout = $true } }
    $ci = Get-LogTail "$base-ci$round.log"
    if ($code -ne 0 -and $ci -notmatch 'no checks reported') { $fail = "CI checks failed:`n$ci" }
    Say "CI DONE: $(if ($fail) { 'FAILED' } else { 'PASSED' })"
    @{ fail = $fail }
}
# Step off whatever branch a session left behind, onto the latest default branch. Detached, because
# a branch can be checked out in only one worktree and the owner's folder may hold the default branch.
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
# The gate a session calls before a merge, with no owner handoff and no needs-human stop; risk is not read. Returns @{ word; text }, word:
# passed | merged | failed | timeout | evidence. With -Merge: the evidence must be the one reviewed ($digest) and $verdict the visual-tester's reply.
function Invoke-MergeGate([int]$issue, [int]$pr, [string]$base, [string]$verdict, [string]$digest, [switch]$Merge) {
    $head = gh pr view $pr --json headRefOid -q .headRefOid; $bad = $LASTEXITCODE
    $labels = @(gh issue view $issue --json labels -q '.labels[].name'); $bad += $LASTEXITCODE
    $body = (gh pr view $pr --json body -q .body) -join "`n"; $bad += $LASTEXITCODE
    $out = @("HEAD: $head")
    $end = { param($word, $text) @{ word = $word; text = (@($out) + $text) -join "`n" } }
    if ($bad -or -not $head) { return & $end 'failed' 'GitHub did not answer for the PR or the issue.' }
    if ($p = Get-HeadProblem $issue $head) { return & $end 'failed' $p }
    $g = Invoke-CheckGate $issue $pr $base 1
    if ($g.timeout) { return & $end 'timeout' $g.fail }
    if ($g.fail) { return & $end 'failed' $g.fail }
    if (Test-VisualRequired $labels "$base-triage.log" $body) {
        $e = Get-Evidence $issue $pr "$base-evidence"
        if ($e.park -or $e.reject) { return & $end 'evidence' "$($e.park)$($e.reject)" }
        if ($e.head -ne $head) { return & $end 'failed' "The PR moved to $($e.head); run the gate again." }
        Set-CheckResults $e.items "$base-checks1.log" $head
        if ($c = @($e.items | Where-Object { $_.ref -like 'check:*' -and -not $_.passed })) { return & $end 'evidence' "The CI run does not report as passed: $($c.ref -join ', ')" }
        $lines = $e.items | ForEach-Object { "$($_.n)|$($_.ref)|$($_.kind)|$($_.criterion)|$($_.windows)|$($_.sha256)" }
        $d = -join [Security.Cryptography.SHA256]::Create().ComputeHash([Text.Encoding]::UTF8.GetBytes($lines -join "`n")).ForEach({ $_.ToString('x2') })
        $out += "DIGEST: $d", "EVIDENCE: $base-evidence"; $out += $e.items | ForEach-Object { "$($_.n). $($_.ref) [$($_.kind)] $($_.criterion): $($_.files -join ' ')" }
        if ($Merge) {
            if ($digest -ne $d) { return & $end 'evidence' 'That is not the evidence that was reviewed.' }
            Remove-Item "$base-visual.log.answer" -ErrorAction SilentlyContinue
            if ($verdict -and (Test-Path $verdict)) { Copy-Item $verdict "$base-visual.log.answer" }
            if ((Get-VisualVerdict "$base-visual.log" $e.items) -ne 'accept') { return & $end 'evidence' 'The visual-tester has not accepted every item of this evidence.' }
        }
    }
    if (-not $Merge) { return & $end 'passed' '' }
    Leave-Branch   # step off the PR branch so it can be deleted
    gh pr merge $pr --squash --delete-branch --match-head-commit $head | Out-Null
    if ($LASTEXITCODE -eq 0) { & $end 'merged' '' } else { & $end 'failed' 'GitHub refused the merge (conflict or branch protection).' }
}
# Works an open PR until it is merged or parked. Returns '' or the reason to park.
function Invoke-PrLoop([int]$issue, [int]$pr, $info, $tier, [string]$model, [string]$issueText, [string]$base) {
    # Each review is the next round of the ladder (Get-Verdict). Major: a sub-issue, a fix, the next round, until accepted. Minor: one fix, no new review.
    # A visual rejection: a fix, a new review; after 3, or with no verdict, opus at xhigh effort alone judges the evidence ($final) until it accepts. Failing checks or CI park after $tier.fix fixes.
    $reason = ''; $rejects = 0; $final = $false
    $reviewer = 'nobody (small task)'; $review = $tier.review; $reviews = 0; $fails = 0
    for ($round = 1; -not $reason; $round++) {
        $sub = 0; $head = gh pr view $pr --json headRefOid -q .headRefOid   # what this round checks and reviews; only it may merge
        $g = Invoke-CheckGate $issue $pr $base $round
        if ($g.timeout) { $reason = $g.fail; break }
        $findings = $g.fail
        if ($findings) {
            if (++$fails -gt $tier.fix) { $reason = "PR #$pr still failed its checks or CI after $($tier.fix) fix rounds. Last findings:`n`n$findings"; break }
        } elseif ($review) {
            $r = Get-Review $issue $pr $issueText "$base-review$round" -Round (++$reviews)
            $reviewer = $r.reviewer
            if (-not $r.verdict) { $reason = "No reviewer returned a verdict. Last log: ``$($r.log)``"; break }
            $open = $r.findings
            if ($r.verdict -eq 'major') {
                $findings = $open; $sub = New-SubIssue $issue "Major review findings on PR #$pr (round $round)" $open
            } elseif ($open) {
                $review = $false; $findings = $open
                gh pr comment $pr --body-file (Save-Body "Minor findings from ${reviewer}:`n`n$open") | Out-Null
            }
        }
        if (-not $findings) {   # last, so it judges the head that would be merged
            $v = Invoke-VisualGate $issue $pr $info.labelNames $issueText $base $round -Final:$final
            if ($v.park -and $final) { $reason = $v.park; break }
            if ($v.park -or ($v.findings -and ++$rejects -gt 3 -and -not $final)) { Say 'NO ACCEPTED EVIDENCE YET. OPUS XHIGH GIVES THE FINAL VERDICT.'; $final = $true; continue }
            if ($v.findings) {
                $findings = $v.findings; $sub = New-SubIssue $issue "Visual review findings on PR #$pr (round $round)" $findings
            }
        }
        if (-not $findings) {
            if ((gh pr view $pr --json headRefOid -q .headRefOid) -ne $head) { Say "PR #$pr GOT A NEW COMMIT: CHECKING IT AGAIN."; $review = $tier.review; continue }; $seen = if ($v.by) { " Visual evidence accepted by $($v.by)." }
            Leave-Branch   # step off the PR branch so it can be deleted
            gh pr merge $pr --squash --delete-branch --match-head-commit $head | Out-Null
            if ($LASTEXITCODE -ne 0) { $reason = "PR #$pr was accepted but merging failed (conflict or branch protection)."; break }
            gh issue close $issue --comment "Merged PR #$pr. Reviewed by $reviewer, accepted in round $round.$seen" | Out-Null
            Say "#$issue MERGED."
            break
        }
        $null = Invoke-Claude (Get-Prompt 'fix-review' @{ ISSUE = $issue; PR = $pr; FINDINGS = $findings }) "$base-fix$round.log" $(if ($round -ge 2) { 'opus' } else { $model }) 'FIXING', 'FIX' -ProjectTools   # a second failure goes to the stronger model
        if ($sub) { gh issue close $sub --comment "Fixed on PR #$pr." | Out-Null }
    }
    $reason
}
