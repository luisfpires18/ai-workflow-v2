# Autonomous loop over GitHub issues. Every step is a fresh agent process, so no context builds up.
# Per issue, by size: investigation (findings, no PR) | small (implement, CI, merge) |
# standard (plan, plan review, implement, CI, review, fix, merge) | large (split into child issues).
# Usage: .\scripts\run.ps1 -Repo <target repo> [-Milestone <title or number>]
#        .\scripts\run.ps1 -Repo <target repo> -Issue <number> [-Size small|standard|large|investigation]
param(
    [string]$Repo = (Get-Location).Path,
    [string]$Milestone = '',      # only this milestone; empty = all open milestones in order
    [int]$MaxIssues = 100,
    [int]$TimeoutMin = 120,       # per agent session
    [int]$RetryWaitMin = 15,      # wait between retries when a usage limit or API error stops Claude
    [int]$MaxRetries = 60,
    [int]$CloseoutRounds = 3,     # full-suite checks per milestone before the owner is asked
    [Alias('Issue')][int]$Only = 0,             # work exactly this issue instead of picking the next ready one
    [Alias('Size')][string]$ForceSize = '' # with -Issue: force the size instead of reading it from the issue
)
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [Text.Encoding]::UTF8   # gh prints UTF-8; without this, accents in issue text break
$root = Split-Path $PSScriptRoot -Parent
# Outside the plugin folder, which is replaced on every plugin update.
$logDir = Join-Path $env:LOCALAPPDATA ("ai-workflow\logs\" + (Split-Path (Resolve-Path $Repo) -Leaf))
New-Item -ItemType Directory -Force $logDir | Out-Null
. (Join-Path $PSScriptRoot 'lib.ps1')
. (Join-Path $PSScriptRoot 'review.ps1')
. (Join-Path $PSScriptRoot 'gates.ps1')

# What each size does. Label an issue size:<name>; unlabelled issues are triaged. model:<id> overrides the model.
$tiers = @{
    investigation = @{ prompt = 'investigate';     pr = $false; model = 'sonnet'; step = 'INVESTIGATING', 'INVESTIGATION' }
    small         = @{ prompt = 'implement-issue'; pr = $true;  model = 'sonnet'; step = 'IMPLEMENTING', 'IMPLEMENTATION'; review = $false; fix = 1 }
    standard      = @{ prompt = 'implement-issue'; pr = $true;  model = 'sonnet'; step = 'IMPLEMENTING', 'IMPLEMENTATION'; review = $true;  fix = 2; plan = $true }
    large         = @{ prompt = 'split';           pr = $false; model = 'opus';   step = 'SPLITTING', 'SPLIT' }
}

if ($ForceSize -and -not $Only) { throw '-Size needs -Issue: a forced size applies to one issue, not to a whole run.' }
if ($ForceSize -and -not $tiers.ContainsKey($ForceSize.ToLower())) { throw "Unknown size '$ForceSize'. Use: $($tiers.Keys -join ', ')." }
if ($Only) { $MaxIssues = 1 }

# Fills {{KEY}} placeholders; {{RULES}} is the shared hard-rule list.
function Get-Prompt([string]$name, [hashtable]$vars) {
    $t = Get-Content -Raw (Join-Path $root "prompts\$name.md")
    $t = $t.Replace('{{RULES}}', (Get-Content -Raw (Join-Path $root 'prompts\rules.md')))
    foreach ($k in $vars.Keys) { $t = $t.Replace("{{$k}}", [string]$vars[$k]) }
    $t
}

# One fresh Claude session. Waits and retries while a usage limit or API error stops it.
# $Step is what it is doing and, optionally, what is done when it ends: 'PLANNING', 'PLAN'.
# Returns the exit code (-1 = timed out).
function Invoke-Claude([string]$prompt, [string]$log, [string]$model, [string[]]$Step, [switch]$ProjectTools) {
    # Lean start (about 8k tokens instead of 59k): no user CLAUDE.md, plugins, hooks, skills or MCP servers.
    $cmd = 'claude -p --permission-mode bypassPermissions --safe-mode --strict-mcp-config --no-chrome --disable-slash-commands --tools Bash,Read,Edit,Write,Grep,Glob'
    # Work sessions in a project that ships its own .claude/settings.json follow that file: its plugins,
    # its .mcp.json, and the account's connectors minus the project's deniedMcpServers. No user settings.
    # Not --strict-mcp-config here: it also removes connectors (LorEvolve and the like).
    if ($ProjectTools -and (Test-Path (Join-Path $Repo '.claude\settings.json'))) {
        $cmd = 'claude -p --permission-mode bypassPermissions --setting-sources project --no-chrome'
    }
    if ($model) { $cmd += " --model $model" }
    if ($model -eq 'fable') { $cmd += ' --fallback-model opus' }
    for ($try = 0; $try -le $MaxRetries; $try++) {
        $code = Invoke-Agent $cmd $prompt $log ($TimeoutMin * 60) $Repo $Step[0]
        if ($code -eq -1) { Say "$($model.ToUpper()) TIMED OUT AFTER $TimeoutMin MIN."; return $code }
        if ($code -eq 0 -and -not (Test-LimitHit $log)) {
            if ($Step[1]) { Say "$($model.ToUpper()) $($Step[1]) DONE. PROCEEDING NEXT STEP" }
            return $code
        }
        Say "$($model.ToUpper()) STOPPED (EXIT $code, LIMIT OR API ERROR). RETRY IN $RetryWaitMin MIN. LOG: $log"
        Start-Sleep -Seconds ($RetryWaitMin * 60)
    }
    throw "Claude still failing after $MaxRetries retries. Last log: $log"
}

function Get-Issue([int]$n) {
    $i = gh issue view $n --json state,labels,title,body,milestone | ConvertFrom-Json
    $i | Add-Member labelNames @($i.labels | ForEach-Object { $_.name }) -PassThru
}

function Park([int]$n, [string]$reason, [string]$logs) {
    Say "#$n PARKED: $(($reason -split "`n")[0])"
    gh issue edit $n --remove-label wip --add-label needs-human | Out-Null
    $file = [IO.Path]::GetTempFileName()   # body from a file: quotes in findings break a command-line argument
    [IO.File]::WriteAllText($file, "Parked by the runner. $reason`n`nLogs: ``$logs-*.log``")
    gh issue comment $n --body-file $file | Out-Null
    Remove-Item $file
}

# Step off whatever branch a session left behind, onto the latest default branch. Detached, because
# a branch can be checked out in only one worktree and the owner's folder may hold the default branch.
function Leave-Branch {
    git checkout -q --detach "origin/$default"
    if ($LASTEXITCODE -ne 0) { throw "Cannot check out origin/$default in $Repo" }
}

# Latest default branch, clean tree. Leftovers of an interrupted session are never deleted:
# on an issue branch they are committed to it, anywhere else they are stashed.
function Sync-Default {
    if (git status --porcelain) {
        if ("$(git symbolic-ref -q --short HEAD)" -like 'issue-*') { git add -A; git commit -q -m 'runner: leftover of an interrupted session' | Out-Null }
        else { git stash push -u -m 'runner: leftover' | Out-Null }
    }
    git fetch origin --quiet
    Leave-Branch
}

# Close an epic (a split large issue) once none of its children is open.
function Close-FinishedEpics {
    $open = gh issue list --state open --limit 500 --json number,body,labels | ConvertFrom-Json
    foreach ($e in $open | Where-Object { @($_.labels | ForEach-Object { $_.name }) -contains 'epic' }) {
        if (-not ($open | Where-Object { [string]$_.body -match "(?i)part of #$($e.number)\b" })) {
            gh issue close $e.number --comment 'All child issues are closed.' | Out-Null
            Say "EPIC #$($e.number) COMPLETE."
        }
    }
}

# A milestone with no open issues gets a full-suite check. The agent files defect issues (the loop
# then works them) or a report issue. The owner closes the milestone; the runner never does.
$closeouts = @{}
function Invoke-Closeouts {
    # Parentheses matter: PowerShell 5.1 passes a JSON array down the pipeline as one object.
    $done = (gh api 'repos/{owner}/{repo}/milestones?state=open&per_page=100' | ConvertFrom-Json) |
        Where-Object { -not $Milestone -or "$($_.number)" -eq $Milestone -or $_.title -match ('^' + [regex]::Escape($Milestone) + '(?![\w.])') } |
        Where-Object { Test-MilestoneDone $_.number }
    foreach ($m in $done) {
        if (gh issue list --state all --milestone $m.title --label milestone-report --json number -q '.[].number') { continue }
        $closeouts[$m.number] = 1 + [int]$closeouts[$m.number]
        if ($closeouts[$m.number] -gt $CloseoutRounds) {
            gh issue create --milestone $m.title --label milestone-report --label needs-human --title "Milestone report: $($m.title)" `
                --body "The full-suite check still finds defects after $CloseoutRounds rounds. Owner: please look." | Out-Null
            continue
        }
        Sync-Default
        $log = Join-Path $logDir ("milestone-$($m.number)-closeout-" + (Get-Date -Format 'yyyyMMdd-HHmmss') + '.log')
        $null = Invoke-Claude (Get-Prompt 'closeout' @{ MILESTONE = $m.title }) $log 'sonnet' "CHECKING MILESTONE '$($m.title)' (ROUND $($closeouts[$m.number]))", 'MILESTONE CHECK' -ProjectTools
    }
}

# The runner works in its own git worktree and removes it when the run ends. The owner's folder,
# its branch and its uncommitted changes are never touched.
$source = (Resolve-Path $Repo).Path
$Repo = "$source-runner"   # beside the repo: same drive, so a big repo does not fill C:
Push-Location $source
try {
    $default = gh repo view --json defaultBranchRef -q .defaultBranchRef.name
    if ($LASTEXITCODE -ne 0 -or -not $default) { throw "No GitHub remote for $source. Run: gh repo create --source . --push" }
    git fetch origin --quiet
    git worktree prune
    if (-not (Test-Path $Repo)) {   # still there only after a run that was killed; it is reused, leftovers kept
        git worktree add -q --detach $Repo "origin/$default"
        if ($LASTEXITCODE -ne 0) { throw "Cannot create the runner worktree at $Repo" }
    }
} finally { Pop-Location }
Say "WORKING IN $Repo"

Push-Location $Repo
try {

    foreach ($l in @('wip', 'FBCA04'), @('needs-human', 'D93F0B'), @('blocked', 'B60205'), @('epic', '5319E7'),
                   @('risk:high', 'B60205'), @('milestone-report', '0E8A16')) {
        gh label create $l[0] --color $l[1] --force | Out-Null
    }
    # A crashed run leaves wip behind. One runner per repo, so any wip is stale.
    gh issue list --state open --label wip --json number -q '.[].number' | ForEach-Object { gh issue edit $_ --remove-label wip | Out-Null }

    for ($n = 0; $n -lt $MaxIssues; $n++) {
        Close-FinishedEpics
        if ($Only) {
            $issue = $Only
            if ((Get-Issue $issue).state -ne 'OPEN') { Say "#$issue IS NOT OPEN."; break }
            gh issue edit $issue --remove-label needs-human | Out-Null   # asking for it by number is the owner's go-ahead
        } else {
            Invoke-Closeouts
            $issue = & (Join-Path $PSScriptRoot 'next-issue.ps1') -Repo $Repo -Milestone $Milestone
            if (-not $issue) { Say 'NO READY ISSUES. DONE.'; break }
        }
        $info = Get-Issue $issue
        Say "STARTING #$issue$(if ($info.milestone) { ' OF ' + ($info.milestone.title -split ':')[0] }) - $($info.title)..."
        $base = Join-Path $logDir ("issue-$issue-" + (Get-Date -Format 'yyyyMMdd-HHmmss'))
        $issueText = "$($info.title)`n`n$($info.body)"

        # Issue lint: no acceptance criteria, no work.
        if (-not (Test-HasCriteria $info.body) -and -not ($info.labelNames -contains 'size:investigation')) {
            Park $issue 'The issue has no acceptance criteria. Add them, then remove the `needs-human` label.' $base
            continue
        }

        # Size: forced by -Size, else from the issue itself (label, then form field), else triage.
        $size = $ForceSize.ToLower()
        if (-not $size) { $size = ($info.labelNames | Where-Object { $_ -like 'size:*' } | Select-Object -First 1) -replace '^size:' }
        if (-not $size) {
            $size = (Get-BodyField $info.body 'Size').ToLower()
            if ((Get-BodyField $info.body 'Type') -match '(?i)investigation') { $size = 'investigation' }
        }
        # Risk always comes from the issue; a forced size never lowers it.
        if ((Get-BodyField $info.body 'Risk') -match '(?i)^high') { $info.labelNames += 'risk:high' }
        if (-not $tiers.ContainsKey("$size")) {
            $null = Invoke-Claude (Get-Prompt 'triage' @{ ISSUE_TEXT = $issueText }) "$base-triage.log" 'haiku' 'TRIAGING'
            $size = Get-Result "$base-triage.log" 'SIZE'
            if (-not $tiers.ContainsKey("$size")) { $size = 'standard' }
            gh label create "size:$size" --color C5DEF5 --force | Out-Null
            gh issue edit $issue --add-label "size:$size" | Out-Null
            if ((Get-Result "$base-triage.log" 'RISK') -eq 'high') { gh issue edit $issue --add-label 'risk:high' | Out-Null; $info.labelNames += 'risk:high' }
        }
        $tier = $tiers[$size]
        $model = $tier.model
        $label = $info.labelNames | Where-Object { $_ -like 'model:*' } | Select-Object -First 1
        if ($label) { $model = $label.Substring(6) }
        Say "SIZE: $($size.ToUpper())"

        Sync-Default
        gh issue edit $issue --add-label wip | Out-Null
        $reason = ''                                             # non-empty = the runner parks the issue
        if ($tier.plan) { $reason = Invoke-PlanPhase $issue $issueText $base }
        if (-not $reason -and -not ((Get-Issue $issue).labelNames -contains 'needs-human')) {
            $null = Invoke-Claude (Get-Prompt $tier.prompt @{ ISSUE = $issue }) "$base-$($tier.prompt).log" $model $tier.step -ProjectTools
        }

        $info2 = Get-Issue $issue
        $pr = if ($tier.pr) { gh pr list --head "issue-$issue" --state open --json number -q '.[0].number' }
        $stop = $info2.labelNames -contains 'needs-human'        # an agent parked it itself
        if (-not $reason -and -not $stop -and -not $pr -and $info2.state -eq 'OPEN' -and -not ($info2.labelNames -contains 'epic')) {
            $reason = "The $($tier.prompt) session ended without a result (no PR, issue still open)."
        }

        # Review findings never park. Major: a sub-issue, a fix, a new review (3 times at most). Minor: one fix, no new review.
        # Only failing checks or CI park, after $tier.fix fixes.
        $reviewer = 'nobody (small task)'; $review = $tier.review; $majors = 0; $fails = 0
        for ($round = 1; $pr -and -not $stop -and -not $reason; $round++) {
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

        if ($reason) { Park $issue $reason $base } else { gh issue edit $issue --remove-label wip | Out-Null }
    }
} finally {
    # Remove the worktree. Uncommitted work of an interrupted session is first committed to its issue
    # branch; if it belongs to no issue branch, the worktree is kept instead of losing it.
    if ((git status --porcelain) -and "$(git symbolic-ref -q --short HEAD)" -like 'issue-*') {
        git add -A; git commit -q -m 'runner: leftover of an interrupted session' | Out-Null
    }
    $dirty = [bool](git status --porcelain)
    Pop-Location
    if ($dirty) { Say "WORKTREE KEPT, IT HOLDS UNCOMMITTED WORK: $Repo" }
    else {
        git -C $source worktree remove --force $Repo
        if ($LASTEXITCODE -ne 0) { Say "COULD NOT REMOVE THE WORKTREE (A PROGRAM MAY HOLD FILES OPEN): $Repo" }
    }
}
