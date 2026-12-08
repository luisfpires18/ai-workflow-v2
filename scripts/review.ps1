# Read-only sessions: reviews and the pre-plan investigation. Dot-sourced by run.ps1 (uses $Repo, $root, $TimeoutMin, Say, Get-Prompt, Invoke-Claude).

# One read-only run of codex or agy (Antigravity) with $prompt; output goes to $log, a finished answer also to $log.answer.
# $EvidenceDir: a visual review of the files there; codex gets $Images attached, agy opens them itself.
function Invoke-Reader([string]$tool, [string]$prompt, [string]$log, [string]$doing, [string]$EvidenceDir, [string[]]$Images) {
    if ($tool -eq 'codex') {
        $cmd = "codex exec -o `"$log.answer`" --sandbox read-only -"; $dir = $Repo
        # Images by relative name, run from the evidence folder: the line stays within cmd's limit.
        if ($EvidenceDir) { $cmd = "codex exec -o `"$log.answer`" -C `"$Repo`" --sandbox read-only $(($Images | ForEach-Object { "-i $_" }) -join ' ') -"; $dir = $EvidenceDir }
        if (Invoke-Agent $cmd $prompt $log ($TimeoutMin * 60) $dir $doing) { Remove-Item "$log.answer" -ErrorAction SilentlyContinue }; return   # failed: no answer
    }
    # agy ignores stdin: the prompt is a file for the run only, not under .git (in a worktree that is a file).
    $file = Join-Path $Repo '.runner-prompt.md'
    [IO.File]::WriteAllText($file, $prompt)
    $cmd = "agy --mode plan --model gemini-4-carbon-high --settings `"$root\prompts\agy-review-settings.json`" --output-format json -p `"Read the file .runner-prompt.md and follow its instructions exactly. Do not write a plan; just answer.`""
    if ($EvidenceDir) { $cmd += " --add-dir `"$EvidenceDir`"" }
    foreach ($model in 'gemini-4-carbon-high', 'claude-opus-5-5-high') {
        $code = Invoke-Agent ($cmd -replace 'gemini-4-carbon-high', $model) '' $log ($TimeoutMin * 60) $Repo $doing
        # agy's log can repeat prompt text, so its answer is only the "response" of the result a finished run prints.
        $result = Select-String -Path $log -Pattern '^\{"conversation_id"' | Select-Object -Last 1 | ForEach-Object { $_.Line | ConvertFrom-Json }
        if ($code -eq 0 -and $result.status -eq 'SUCCESS') { [IO.File]::WriteAllText("$log.answer", [string]$result.response); break }   # finished: its words are no limit
        # agy's Claude models have their own quota, separate from Gemini's. Not for evidence: there Gemini is the point.
        if ($EvidenceDir -or $model -like 'claude*' -or -not (Test-LimitHit $log)) { break }
        Say 'AGY GEMINI OUT OF USAGE. TRYING AGY WITH CLAUDE OPUS.'
        Remove-Item $log   # else the Gemini error would make a Claude answer look like a limit hit
    }
    Remove-Item $file -ErrorAction SilentlyContinue
}

# Investigation before planning, on a non-Claude model, so the planner starts from a short brief
# instead of spending its own context on exploring. agy first, then codex. Returns the brief,
# or '' when neither is installed or answers; the planner then investigates by itself.
function Get-Brief([int]$issue, [string]$issueText, [string]$logBase) {
    $prompt = Get-Prompt 'brief' @{ ISSUE = $issue; ISSUE_TEXT = $issueText }
    foreach ($tool in 'agy', 'codex') {
        if (-not (Get-Command $tool -ErrorAction SilentlyContinue)) { continue }
        $log = "$logBase-brief-$tool.log"
        Invoke-Reader $tool $prompt $log 'INVESTIGATING'
        if (-not (Test-Path $log)) { continue }
        $m = [regex]::Matches("$(Get-Content -Raw -Encoding UTF8 "$log.answer" -ErrorAction SilentlyContinue)", '(?ms)^BRIEF-START\s*$(.*?)^BRIEF-END\s*$') | Select-Object -Last 1
        if ($m -and $m.Groups[1].Value.Trim()) { Say "$($tool.ToUpper()) INVESTIGATION DONE. PROCEEDING NEXT STEP"; return $m.Groups[1].Value.Trim() }
        if (Test-LimitHit $log) { Say "$($tool.ToUpper()) OUT OF USAGE. TRYING THE NEXT TOOL." }
    }
    ''
}

# Sends a review prompt to the first reviewer that answers: codex, then agy (Antigravity), then
# claude opus, then opus at xhigh effort. A reviewer that is not installed, fails or gives no verdict is skipped. -Final: only the last.
# $Step: 'REVIEWING', 'REVIEW'. Returns @{ verdict = 'accept' | 'minor' | 'major' | ''; reviewer; log }.
function Get-Verdict([string]$prompt, [string]$logBase, [string[]]$Step, [switch]$Final) {
    $verdict = ''; $log = ''
    foreach ($reviewer in $(if ($Final) { 'claude-xhigh' } else { 'codex', 'agy', 'claude', 'claude-xhigh' })) {
        if (-not (Get-Command ($reviewer -replace '-xhigh') -ErrorAction SilentlyContinue)) { continue }
        $log = "$logBase-$reviewer.log"
        if ($reviewer -like 'claude*') { Save-Answer (Invoke-Claude $prompt $log 'opus' $Step[0] -Effort ($reviewer -replace '^claude-?')) $log } else { Invoke-Reader $reviewer $prompt $log $Step[0] }
        $verdict = Get-Result "$log.answer" 'VERDICT'
        $name = ($reviewer -replace 'claude', 'opus' -replace '-', ' ').ToUpper()
        if ($verdict -in 'accept', 'minor', 'major') { Say "$name $($Step[1]) DONE: $(if ($verdict -eq 'accept') { 'ACCEPTED' } else { "NEED CHANGES ($($verdict.ToUpper()))" })"; break }
        $verdict = ''
        if (Test-LimitHit $log) { Say "$name OUT OF USAGE. TRYING THE NEXT REVIEWER." } else { Say "$name GAVE NO VERDICT. TRYING THE NEXT REVIEWER." }
    }
    @{ verdict = $verdict; reviewer = $reviewer; log = $log }
}

# Major findings become a sub-issue of $parent. The caller works it at once and closes it. Returns its number.
# shortcut: a run that dies in between leaves it open; the loop then picks it and parks it for lacking criteria.
function New-SubIssue([int]$parent, [string]$title, [string]$findings) {
    $n = [int]((gh issue create --title $title --label wip --body-file (Save-Body "Part of #$parent.`n`n$findings")) -split '/')[-1]
    if ($n) { gh api "repos/{owner}/{repo}/issues/$parent/sub_issues" -F "sub_issue_id=$(gh api "repos/{owner}/{repo}/issues/$n" --jq .id)" | Out-Null }
    Say "MAJOR FINDINGS: $(if ($n) { "SUB-ISSUE #$n OPENED, WORKING IT NOW." } else { 'SUB-ISSUE NOT OPENED. FIXING THEM ANYWAY.' })"
    $n
}

function Get-Review([int]$issue, [int]$pr, [string]$issueText, [string]$logBase, [switch]$Final) {
    # shortcut: only huge single files are cut; a PR with very many big files can still overflow and get parked.
    Get-Verdict (Get-Prompt 'review' @{ ISSUE = $issue; PR = $pr; ISSUE_TEXT = $issueText; DIFF = Limit-Diff ((gh pr diff $pr) -join "`n") }) $logBase 'REVIEWING', 'REVIEW' -Final:$Final
}

# Plan phase for an issue: a read-only investigation writes a brief, a fresh planner posts a
# "## Plan" comment, a reviewer accepts it or asks for changes. Major: a sub-issue, the planner revises, a new review (3 times at most).
# Minor, or still open after that: the findings go to the implementer. Returns '' to go on, else the reason to park.
# An issue that already carries a "Plan accepted" comment skips the phase (resume, or the owner's own plan).
function Invoke-PlanPhase([int]$issue, [string]$issueText, [string]$logBase) {
    $findings = 'None. This is the first draft.'; $sub = 0
    for ($round = 1; ; $round++) {
        $comments = @((gh issue view $issue --json comments | ConvertFrom-Json).comments | ForEach-Object { [string]$_.body })
        if ($comments | Where-Object { $_ -match '^\s*Plan accepted' }) { return '' }
        if ($round -eq 1) { $brief = Get-Brief $issue $issueText $logBase; if (-not $brief) { $brief = 'None. Investigate the repository yourself.' } }

        $null = Invoke-Claude (Get-Prompt 'plan' @{ ISSUE = $issue; FINDINGS = $findings; BRIEF = $brief }) "$logBase-plan$round.log" 'fable' 'PLANNING', 'PLAN' -ProjectTools
        if ($sub) { gh issue close $sub --comment "Plan of #$issue revised." | Out-Null }
        $issueNow = gh issue view $issue --json comments,labels | ConvertFrom-Json
        if (@($issueNow.labels | ForEach-Object { $_.name }) -contains 'needs-human') { return '' }   # the planner parked it
        $plan = @($issueNow.comments | ForEach-Object { [string]$_.body } | Where-Object { $_ -match '^\s*## Plan' }) | Select-Object -Last 1
        if (-not $plan) { return 'The planning session posted no `## Plan` comment.' }

        $r = Get-Verdict (Get-Prompt 'plan-review' @{ ISSUE = $issue; ISSUE_TEXT = $issueText; PLAN = $plan }) "$logBase-planreview$round" 'REVIEWING THE PLAN', 'PLAN REVIEW'
        if ($r.verdict -eq 'accept') {
            gh issue comment $issue --body "Plan accepted by $($r.reviewer)." | Out-Null
            return ''
        }
        if (-not $r.verdict) { return "No reviewer returned a verdict on the plan. Last log: ``$($r.log)``" }
        $findings = Get-LogTail "$($r.log).answer"
        if ($r.verdict -eq 'minor' -or $round -gt 3) {   # the code review is the gate, so the plan never parks on findings
            gh issue comment $issue --body-file (Save-Body "Plan accepted with open findings from $($r.reviewer). The implementer settles them:`n`n$findings") | Out-Null
            return ''
        }
        $sub = New-SubIssue $issue "Revise the plan of #$issue (review round $round)" $findings
    }
}

# A rejection counts whatever else is missing; an accept counts only with an observation of every file of every item.
function Get-VisualVerdict([string]$log, $items) {
    $verdict = Get-Result "$log.answer" 'VERDICT'; if ($verdict -in 'reject', 'unverified') { return $verdict }
    if ($verdict -ne 'accept') { if (-not (Test-Path "$log.answer") -and (Test-LimitHit $log)) { return 'unavailable' }; return 'failed' }
    $text = [IO.File]::ReadAllText("$log.answer")
    foreach ($i in $items) {
        $n = $i.n; $files = $i.files
        if ($i.ref -like 'check:*') { $files = ''; if ($text -notmatch "(?im)^\W*PROVES $n\W+yes\b") { return 'unverified' } }
        foreach ($f in $files) { if ($text -notmatch "(?im)^\W*SEEN $n\b.*(?<![\w-])$([regex]::Escape($f))") { return 'incomplete' } }
    }
    'accept'
}

# codex and agy each review alone, claude only when neither can run. All take images only (tests/visual-smoke.ps1), so audio and
# timing need a passed test. Returns @{ results; findings (for the fixer); park (no honest verdict) }. -Final: only claude opus at xhigh effort judges, and what it cannot verify is a finding, not a park.
function Get-VisualReview($items, [string]$dir, [string]$issueText, [string]$logBase, [switch]$Final,
        [string[]]$installed = @($(if ($Final) { 'claude' } else { 'codex', 'agy', 'claude' }) | Where-Object { Get-Command $_ -ErrorAction SilentlyContinue })) {
    $mine = @($items | Where-Object { if ($_.ref -like 'check:*') { $_.passed } else { $_.kind -eq 'visual' } }); $open = @($items | Where-Object { $mine -notcontains $_ })
    $images = @($mine | ForEach-Object { $_.files } | Where-Object { $_ })
    $list = foreach ($i in $items) {
        $what = if ($mine -notcontains $i) { 'not given to you; do not judge it' }
            elseif ($i.ref -like 'check:*') { "the project test '$($i.ref.Substring(6))', which passed in this round" }
            else { "files $($i.files -join ', ')" }
        "Item $($i.n) ($($i.kind)): $($i.criterion) [$what]"
    }
    $prompt = Get-Prompt 'visual-review' @{ DIR = $dir; ITEMS = $list -join "`n"; ISSUE_TEXT = $issueText }; $results = @()
    foreach ($name in 'codex', 'agy', 'claude') {
        if (-not $mine -or ($name -eq 'claude' -and @($results | Where-Object { $_.verdict -ne 'unavailable' }))) { break }
        $r = @{ name = $name; model = @{ codex = 'default'; agy = 'gemini-4-carbon-high'; claude = 'opus' }[$name]; verdict = 'unavailable'; why = 'not installed'; seen = @(); log = "$logBase-$name.log" }
        $results += $r
        if ($installed -notcontains $name) { continue }
        if ($name -eq 'claude') { Save-Answer (Invoke-Claude $prompt $r.log 'opus' 'REVIEWING THE EVIDENCE' -ViewDir $dir -Effort $(if ($Final) { 'xhigh' })) $r.log }
        else { Invoke-Reader $name $prompt $r.log 'REVIEWING THE EVIDENCE' $dir $images }
        $r.verdict = Get-VisualVerdict $r.log $mine; $r.why = if ($r.verdict -eq 'unavailable') { 'out of usage' }
        if ($name -eq 'codex' -and (Get-Content -Raw $r.log -ErrorAction SilentlyContinue) -match '(?m)^model: (\S+)') { $r.model = $Matches[1] }
        $text = Get-Content -Raw -Encoding UTF8 "$($r.log).answer" -ErrorAction SilentlyContinue
        $r.seen = @([regex]::Matches("$text", '(?m)^\W*(SEEN|PROVES) \d+.*$') | ForEach-Object { $_.Value.Trim() } | Select-Object -Unique)
        Say "$($name.ToUpper()) EVIDENCE REVIEW DONE: $($r.verdict.ToUpper())"
    }
    $rejected = @($results | Where-Object { $_.verdict -eq 'reject' })
    $unsure = @($results | Where-Object { $_.verdict -in 'unverified', 'incomplete', 'failed' })
    $park = ''; $findings = ''
    if ($rejected) { $findings = ($rejected | ForEach-Object { "$($_.name) rejects:`n$(Get-LogTail "$($_.log).answer" 3000)" }) -join "`n`n" }
    elseif ($unsure) { $park = "Visual evidence is not verified.`n`n$(($unsure | ForEach-Object { "$($_.name) $($_.verdict) (``$($_.log)``):`n$(Get-LogTail "$($_.log).answer" 3000)" }) -join "`n`n")" }
    elseif ($open) { $park = "Not verified: $(($open | ForEach-Object { "$($_.kind) of '$($_.criterion)' ($($_.ref))" }) -join '; '). Frames and numbers do not prove audio or timing; a passing ``check:`` test does." }
    elseif (-not @($results | Where-Object { $_.verdict -eq 'accept' })) { $park = 'No reviewer is available for the visual evidence.' }
    @{ results = $results; findings = $(if ($Final) { "$findings$park" } else { $findings }); park = $(if (-not $Final) { $park }) }
}
