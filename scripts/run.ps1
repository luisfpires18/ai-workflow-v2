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
. (Join-Path $PSScriptRoot 'evidence.ps1')
# What each size does. The size comes from the issue's Size or Type field, else triage.
$tiers = @{
    investigation = @{ prompt = 'investigate';     pr = $false; model = 'sonnet'; step = 'INVESTIGATING', 'INVESTIGATION' }
    small         = @{ prompt = 'implement-issue'; pr = $true;  model = 'sonnet'; step = 'IMPLEMENTING', 'IMPLEMENTATION'; review = $false; fix = 1 }
    standard      = @{ prompt = 'implement-issue'; pr = $true;  model = 'sonnet'; step = 'IMPLEMENTING', 'IMPLEMENTATION'; review = $true;  fix = 2; plan = $true }
    large         = @{ prompt = 'split';           pr = $false; model = 'opus';   step = 'SPLITTING', 'SPLIT' }
}
if ($ForceSize -and -not $Only) { throw '-Size needs -Issue: a forced size applies to one issue, not to a whole run.' }
if ($ForceSize -and -not $tiers.ContainsKey($ForceSize.ToLower())) { throw "Unknown size '$ForceSize'. Use: $($tiers.Keys -join ', ')." }
if ($Only) { $MaxIssues = 1 }
# One fresh Claude session. Waits and retries while a usage limit or API error stops it.
# $Step is what it is doing and, optionally, what is done when it ends: 'PLANNING', 'PLAN'.
# Returns the exit code (-1 = timed out).
function Invoke-Claude([string]$prompt, [string]$log, [string]$model, [string[]]$Step, [switch]$ProjectTools, [string]$ViewDir, [string]$Effort) {
    # Lean start (about 8k tokens instead of 59k): no user CLAUDE.md, plugins, hooks, skills or MCP servers.
    $cmd = 'claude -p --permission-mode bypassPermissions --safe-mode --strict-mcp-config --no-chrome --disable-slash-commands --tools Bash,Read,Edit,Write,Grep,Glob'
    # Work sessions in a project that ships its own .claude/settings.json follow that file: its plugins,
    # its .mcp.json, and the account's connectors minus the project's deniedMcpServers. No user settings.
    # Not --strict-mcp-config here: it also removes connectors (LorEvolve and the like).
    if ($ProjectTools -and (Test-Path (Join-Path $Repo '.claude\settings.json'))) {
        $cmd = 'claude -p --permission-mode bypassPermissions --setting-sources project --no-chrome'
    }
    if ($ViewDir) { $cmd = $cmd.Replace('Bash,Read,Edit,Write,Grep,Glob', 'Read,Grep,Glob') + " --add-dir `"$ViewDir`"" }   # evidence review: read only
    if ($model) { $cmd += " --model $model" + $(if ($model -eq 'fable') { ' --fallback-model opus' }) + $(if ($Effort) { " --effort $Effort" }) }
    for ($try = 0; $try -le $MaxRetries; $try++) {
        $code = Invoke-Agent $cmd $prompt $log ($TimeoutMin * 60) $Repo $Step[0]
        if ($code -eq -1) { Say "$($model.ToUpper()) TIMED OUT AFTER $TimeoutMin MIN."; return $code }
        if ($code -eq 0 -and -not (Test-LimitHit $log)) {
            if ($Step[1]) { Say "$($model.ToUpper()) $($Step[1]) DONE. PROCEEDING NEXT STEP" }
            return $code
        }
        if ($model -eq 'fable') { Say 'FABLE UNAVAILABLE. SWITCHING TO OPUS.'; $model = 'opus'; $cmd = $cmd.Replace(' --model fable --fallback-model opus', ' --model opus') -replace ' --effort \S+', ' --effort xhigh'; $try--; continue }
        Say "$($model.ToUpper()) STOPPED (EXIT $code, LIMIT OR API ERROR). RETRY IN $RetryWaitMin MIN. LOG: $log"
        Start-Sleep -Seconds ($RetryWaitMin * 60)
    }
    throw "Claude still failing after $MaxRetries retries. Last log: $log"
}
function Get-Issue([int]$n) {
    gh issue view $n --json state,title,body,milestone | ConvertFrom-Json
}
function Park([int]$n, [string]$reason, [string]$logs) {
    Say "#$n PARKED: $(($reason -split "`n")[0])"
    gh issue comment $n --body-file (Save-Body "Parked by the runner. $reason`n`nLogs: ``$logs-*.log``") | Out-Null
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
# A milestone with no open issues gets a full-suite check. The agent files defect issues (the loop
# then works them) or a closed report issue. The owner closes the milestone; the runner never does.
$closeouts = @{}
function Invoke-Closeouts {
    # Parentheses matter: PowerShell 5.1 passes a JSON array down the pipeline as one object.
    $done = (gh api 'repos/{owner}/{repo}/milestones?state=open&per_page=100' | ConvertFrom-Json) |
        Where-Object { -not $Milestone -or "$($_.number)" -eq $Milestone -or $_.title -match ('^' + [regex]::Escape($Milestone) + '(?![\w.])') } |
        Where-Object { Test-MilestoneDone $_.number }
    foreach ($m in $done) {
        $report = "Milestone report: $($m.title)"
        if (@(gh issue list --state all --milestone $m.title --limit 1000 --json title -q '.[].title') -contains $report) { continue }
        $closeouts[$m.number] = 1 + [int]$closeouts[$m.number]
        if ($closeouts[$m.number] -gt $CloseoutRounds) {
            $n = gh issue create --milestone $m.title --title $report --body "The full-suite check still finds defects after $CloseoutRounds rounds. Owner: please look."
            gh issue close ($n -split '/')[-1] | Out-Null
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
Add-EvidenceExclude $Repo
Say "WORKING IN $Repo"
Push-Location $Repo
try {
    $tried = @()   # parked or worked in this run: not picked again
    for ($n = 0; $n -lt $MaxIssues; $n++) {
        if ($Only) {
            $issue = $Only
            if ((Get-Issue $issue).state -ne 'OPEN') { Say "#$issue IS NOT OPEN."; break }
        } else {
            Invoke-Closeouts
            $issue = & (Join-Path $PSScriptRoot 'next-issue.ps1') -Repo $Repo -Milestone $Milestone -Exclude $tried
            if (-not $issue) { Say 'NO READY ISSUES. DONE.'; break }
        }
        $tried += $issue
        $info = Get-Issue $issue
        Say "STARTING #$issue$(if ($info.milestone) { ' OF ' + ($info.milestone.title -split ':')[0] }) - $($info.title)..."
        $base = Join-Path $logDir ("issue-$issue-" + (Get-Date -Format 'yyyyMMdd-HHmmss'))
        $issueText = "$($info.title)`n`n$($info.body)"
        # Size: forced by -Size, else from the issue itself (form fields), else triage.
        $size = $ForceSize.ToLower()
        if (-not $size) {
            $size = (Get-BodyField $info.body 'Size').ToLower()
            if ((Get-BodyField $info.body 'Type') -match '(?i)investigation') { $size = 'investigation' }
        }
        # Issue lint: no acceptance criteria, no work.
        if (-not (Test-HasCriteria $info.body) -and $size -ne 'investigation') {
            Park $issue 'The issue has no acceptance criteria. Add them and run it again.' $base
            continue
        }
        $unsized = -not $tiers.ContainsKey("$size")   # triage: the size if unknown, and whether the criteria need visual evidence
        if ($unsized -or $tiers[$size].pr) { $null = Invoke-Claude (Get-Prompt 'triage' @{ ISSUE_TEXT = $issueText }) "$base-triage.log" 'haiku' 'TRIAGING' }
        if ($unsized) {
            $size = Get-Result "$base-triage.log" 'SIZE'
            if (-not $tiers.ContainsKey("$size")) { $size = 'standard' }
        }
        $tier = $tiers[$size]
        $model = $tier.model
        Say "SIZE: $($size.ToUpper())"
        Sync-Default
        $reason = ''                                             # non-empty = the runner parks the issue
        if ($tier.plan) { $reason = Invoke-PlanPhase $issue $issueText $base }
        if (-not $reason) {
            foreach ($try in 1, 2) { if ((Invoke-Claude (Get-Prompt $tier.prompt @{ ISSUE = $issue }) "$base-$($tier.prompt).log" $model $tier.step -ProjectTools) -ne -1) { break } }   # timed out: a fresh session continues the branch, once
            if ((Get-Result "$base-$($tier.prompt).log" 'RESULT') -eq 'needs-human') { $reason = 'The session needs a human decision; its question is on the issue.' }
        }
        $pr = if ($tier.pr) { gh pr list --head "issue-$issue" --state open --json number -q '.[0].number' }
        if (-not $reason -and -not $pr -and (Get-Issue $issue).state -eq 'OPEN') {
            $reason = "The $($tier.prompt) session ended without a result (no PR, issue still open)."
        }
        if (-not $reason -and $pr) { $reason = Invoke-PrLoop $issue $pr $tier $model $issueText $base }
        if ($reason) { Park $issue $reason $base }
    }
} finally {
    # Remove the worktree. Uncommitted work of an interrupted session is first committed to its issue
    # branch; if it belongs to no issue branch, the worktree is kept instead of losing it.
    if ((git status --porcelain) -and "$(git symbolic-ref -q --short HEAD)" -like 'issue-*') {
        git add -A; git commit -q -m 'runner: leftover of an interrupted session' | Out-Null
    }
    $dirty = [bool](git status --porcelain)
    Save-Evidence $Repo $logDir
    Pop-Location
    if ($dirty) { Say "WORKTREE KEPT, IT HOLDS UNCOMMITTED WORK: $Repo" }
    else {
        git -C $source worktree remove --force $Repo
        if ($LASTEXITCODE -ne 0) { Say "COULD NOT REMOVE THE WORKTREE (A PROGRAM MAY HOLD FILES OPEN): $Repo" }
    }
}
