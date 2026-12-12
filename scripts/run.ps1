# Autonomous loop over GitHub issues. Every step is a fresh agent process, so no context builds up.
# Per issue, by size: investigation (findings, no PR) | large (split into child issues) |
# small and standard: handed to /ai-workflow:issue (plan, review ladder, testers, merge gate).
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
. (Join-Path $PSScriptRoot 'worktree.ps1')
# What each size does. The size comes from the issue's Size or Type field, else triage.
$tiers = @{
    investigation = @{ prompt = 'investigate';     pr = $false; model = 'sonnet'; step = 'INVESTIGATING', 'INVESTIGATION' }
    small         = @{}   # small and standard: /ai-workflow:issue (Invoke-Handoff)
    standard      = @{}
    large         = @{ prompt = 'split';           pr = $false; model = 'opus';   step = 'SPLITTING', 'SPLIT' }
}
if ($ForceSize -and -not $Only) { throw '-Size needs -Issue: a forced size applies to one issue, not to a whole run.' }
if ($ForceSize -and -not $tiers.ContainsKey($ForceSize.ToLower())) { throw "Unknown size '$ForceSize'. Use: $($tiers.Keys -join ', ')." }
if ($Only) { $MaxIssues = 1 }
function Get-Issue([int]$n) {
    Read-Gh { gh issue view $n --json state,title,body,milestone }
}
function Park([int]$n, [string]$reason, [string]$logs) {
    Say "#$n PARKED: $(($reason -split "`n")[0]). Logs: $logs-*.log"
    $body = Save-Body "Parked by the runner. $reason"; gh issue comment $n --body-file $body | Out-Null; Remove-Item $body
}
# A milestone with no open issues gets a full-suite check. The agent files defect issues (the loop
# then works them) or a closed report issue. The owner closes the milestone; the runner never does.
$closeouts = @{}
function Invoke-Closeouts {
    # Parentheses matter: PowerShell 5.1 passes a JSON array down the pipeline as one object.
    $done = (Read-Gh { gh api 'repos/{owner}/{repo}/milestones?state=open&per_page=100' }) |
        Where-Object { -not $Milestone -or "$($_.number)" -eq $Milestone -or $_.title -match ('^' + [regex]::Escape($Milestone) + '(?![\w.])') } |
        Where-Object { $_.title -ne 'Unplanned' -and (Test-MilestoneDone $_.number) }   # Unplanned holds /ai-workflow:issue work that fits no milestone: never closed out
    foreach ($m in $done) {
        $lock = Lock-Work "milestone-$($m.number)"; if (-not $lock) { continue }
        try {
            $report = "Milestone report: $($m.title)"
            if (-not (Test-MilestoneDone $m.number) -or @(gh issue list --state all --milestone $m.title --limit 1000 --json title -q '.[].title') -contains $report) { continue }   # rechecked under the lock
            $closeouts[$m.number] = 1 + [int]$closeouts[$m.number]
            if ($closeouts[$m.number] -gt $CloseoutRounds) {
                $n = gh issue create --milestone $m.title --title $report --body "The full-suite check still finds defects after its last round. Owner: please look."
                gh issue close ($n -split '/')[-1] | Out-Null
                continue
            }
            $why = Enter-Worktree "milestone-$($m.number)"; if ($why) { Say $why; continue }
            $log = Join-Path $logDir ("milestone-$($m.number)-closeout-" + (Get-Date -Format 'yyyyMMdd-HHmmss') + '.log')
            $null = Invoke-Claude (Get-Prompt 'closeout' @{ MILESTONE = $m.title }) $log 'sonnet' "CHECKING MILESTONE '$($m.title)' (ROUND $($closeouts[$m.number]))", 'MILESTONE CHECK' -ProjectTools
        } finally { Exit-Worktree $lock }
    }
}
# Small and standard issues: /ai-workflow:issue (role agents, review ladder, testers, merge gate). Never parks: launched again while the issue is open.
function Invoke-Handoff([int]$issue) {
    $tools = if (Test-Path (Join-Path $source '.claude\settings.json')) { '' } else { ' --strict-mcp-config --tools Bash,Read,Edit,Write,Grep,Glob,Agent,PowerShell' }
    for ($try = 1; (Get-Issue $issue).state -eq 'OPEN'; $try++) {
        $log = Join-Path $logDir "issue-$issue-$(Get-Date -Format 'yyyyMMdd-HHmmss')-session$try.log"
        $null = Invoke-Agent "claude -p `"/ai-workflow:issue $issue`" --permission-mode bypassPermissions --setting-sources project --plugin-dir `"$root`" --no-chrome$tools" '' $log ($TimeoutMin * 60) $source 'WORKING THE ISSUE'
        if (Select-String -Path $log -Pattern 'RUNNING IN ANOTHER SESSION' -Quiet) { return }
        if (Test-LimitHit $log) { Say "USAGE LIMIT. RETRY IN $RetryWaitMin MIN."; Start-Sleep -Seconds ($RetryWaitMin * 60) }
    }
}
# One issue, from lock to merge or park. The lock is held on entry and released on every way out.
function Invoke-Issue([int]$issue, $lock) {
    $handoff = $false
    try {
        $info = Get-Issue $issue
        if ($info.state -ne 'OPEN') { Say "#$issue IS NOT OPEN."; return }   # another session may have closed it since the pick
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
            return
        }
        $why = Enter-Worktree "issue-$issue"; if ($why) { Park $issue $why $base; return }   # every agent, triage included, works on the issue's branch
        $unsized = -not $tiers.ContainsKey("$size")   # triage: the size if unknown
        if ($unsized) {
            $null = Invoke-Claude (Get-Prompt 'triage' @{ ISSUE_TEXT = $issueText }) "$base-triage.log" 'haiku' 'TRIAGING'
            $size = Get-Result "$base-triage.log" 'SIZE'
            if (-not $tiers.ContainsKey("$size")) { $size = 'standard' }
        }
        Say "SIZE: $($size.ToUpper())"
        if ($size -in 'small', 'standard') { $handoff = $true; return }   # /ai-workflow:issue works it under its own claim, once this lock is released
        $tier = $tiers[$size]
        # Never parks: five sessions on the tier's model, then opus until the issue is closed. A timed-out session is continued by the next.
        for ($try = 1; ; $try++) {
            $log = "$base-$($tier.prompt)$(if ($try -gt 1) { $try }).log"; $note = if ($try -gt 1) { "`n`nAn earlier session ended without a result. $(if ($human) { 'No human will answer. Settle every open question yourself, write the choice and its reason, and finish.' } else { 'Continue with a different approach.' })" }
            $null = Invoke-Claude ((Get-Prompt $tier.prompt @{ ISSUE = $issue }) + $note) $log $(if ($try -gt 5) { 'opus' } else { $tier.model }) $tier.step -ProjectTools
            $human = (Get-Result $log 'RESULT') -eq 'needs-human'
            $ok = (Get-Issue $issue).state -ne 'OPEN'; Save-Metric 'accept' @{ ok = [bool]$ok }   # an exit 0 that left the issue open failed
            if ($ok) { break }
        }
    } finally { Exit-Worktree $lock; if ($handoff) { Invoke-Handoff $issue } }
}
# Each issue runs in its own worktree under its own lock (worktree.ps1), so parallel sessions never collide.
# The owner's folder, its branch and its uncommitted changes are never touched.
$source = (Resolve-Path $Repo).Path
$Repo = ''   # set by Enter-Worktree
Push-Location $source
try {
    $default = Get-Target
    if ($LASTEXITCODE -ne 0 -or -not $default) { throw "No GitHub remote for $source. Run: gh repo create --source . --push" }
    git fetch origin --quiet
    Add-EvidenceExclude $source
    $tried = @()   # parked, worked or refused in this run: not picked again
    for ($n = 0; $n -lt $MaxIssues; $n++) {
        if ($Only) { $issue = $Only }
        else {
            Invoke-Closeouts
            $issue = & (Join-Path $PSScriptRoot 'next-issue.ps1') -Repo $source -Milestone $Milestone -Exclude $tried
            if (-not $issue) { Say 'NO READY ISSUES. DONE.'; break }
        }
        $tried += $issue
        $lock = Lock-Work "issue-$issue"
        if (-not $lock) { Say "#$issue IS RUNNING IN ANOTHER SESSION. SKIPPED."; $n--; if ($Only) { break }; continue }
        Invoke-Issue $issue $lock
    }
    if (-not $MaxIssues) { Invoke-Closeouts }   # -MaxIssues 0: close-out only (/run)
} finally { Pop-Location }
