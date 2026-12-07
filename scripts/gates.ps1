# Script-enforced gates, dot-sourced by run.ps1 (uses its $Repo, $default, $TimeoutMin).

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
