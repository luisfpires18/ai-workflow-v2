# Script-enforced gates, dot-sourced by run.ps1 (uses its $Repo, $default, $TimeoutMin, Invoke-Claude,
# Get-Issue, Leave-Branch).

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

# Works an open PR until it is merged, left to the owner, or parked. Returns '' or the reason to park.
function Invoke-PrLoop([int]$issue, [int]$pr, $info, $tier, [string]$model, [string]$issueText, [string]$base) {
    # Review findings never park. Major: a sub-issue, a fix, a new review (3 times at most). Minor: one fix, no new review.
    # Only failing checks or CI park, after $tier.fix fixes.
    $reason = ''; $stop = $false
    $reviewer = 'nobody (small task)'; $review = $tier.review; $majors = 0; $fails = 0
    for ($round = 1; -not $stop -and -not $reason; $round++) {
        $sub = 0
        $findings = Invoke-Checks $issue "$base-checks$round.log"

        # CI, if the repo has any.
        if (-not $findings) {
            Start-Sleep -Seconds 20
            $code = Invoke-Agent "gh pr checks $pr --watch" '' "$base-ci$round.log" ($TimeoutMin * 60) $Repo 'WAITING FOR CI'
            if ($code -eq -1) { $reason = "CI for PR #$pr did not finish in $TimeoutMin min."; break }
            $ci = Get-LogTail "$base-ci$round.log"
            if ($code -ne 0 -and $ci -notmatch 'no checks reported') { $findings = "CI checks failed:`n$ci" }
            Say "CI DONE: $(if ($findings) { 'FAILED' } else { 'PASSED' })"
        }

        if ($findings) {
            if (++$fails -gt $tier.fix) { $reason = "PR #$pr still failed its checks or CI after $($tier.fix) fix rounds. Last findings:`n`n$findings"; break }
        } elseif ($review) {
            $r = Get-Review $issue $pr $issueText "$base-review$round"
            $reviewer = $r.reviewer
            if (-not $r.verdict) { $reason = "No reviewer returned a verdict. Last log: ``$($r.log)``"; break }
            $open = if ($r.verdict -ne 'accept') { Get-LogTail $r.log }
            if ($r.verdict -eq 'major' -and $majors++ -lt 3) {
                $findings = $open; $sub = New-SubIssue $issue "Major review findings on PR #$pr (round $round)" $open
            } elseif ($open) {
                $review = $false
                if ($r.verdict -eq 'minor') { $findings = $open }
                gh pr comment $pr --body "$(if ($findings) { 'Minor findings' } else { 'Major findings still open after 3 fix rounds, not fixed. Findings' }) from ${reviewer}:`n`n$open" | Out-Null
            }
        }

        if (-not $findings) {
            if ($info.labelNames -contains 'risk:high') {
                gh issue edit $issue --remove-label wip --add-label needs-human | Out-Null
                gh issue comment $issue --body "PR #$pr passed CI and review by $reviewer. High risk: the owner merges it." | Out-Null
                Say "#$issue WAITS FOR OWNER APPROVAL (HIGH RISK)."
                break
            }
            Leave-Branch   # step off the PR branch so it can be deleted
            gh pr merge $pr --squash --delete-branch | Out-Null
            if ($LASTEXITCODE -ne 0) { $reason = "PR #$pr was accepted but merging failed (conflict or branch protection)."; break }
            gh issue close $issue --comment "Merged PR #$pr. Reviewed by $reviewer, accepted in round $round." | Out-Null
            Say "#$issue MERGED."
            break
        }

        $null = Invoke-Claude (Get-Prompt 'fix-review' @{ ISSUE = $issue; PR = $pr; FINDINGS = $findings }) "$base-fix$round.log" $(if ($round -ge 2) { 'opus' } else { $model }) 'FIXING', 'FIX' -ProjectTools   # a second failure goes to the stronger model
        if ($sub) { gh issue close $sub --comment "Fixed on PR #$pr." | Out-Null }
        $stop = (Get-Issue $issue).labelNames -contains 'needs-human'
    }
    $reason
}
