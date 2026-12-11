# Read-only sessions: reviews and the pre-plan investigation. Dot-sourced by run.ps1 (uses $Repo, $root, $TimeoutMin, Say, Get-Prompt, Invoke-Claude).
# One read-only run of codex or agy (Antigravity) with $prompt; output goes to $log, a finished answer also to $log.answer. $EvidenceDir: a visual review of the files there; codex gets $Images attached, agy opens them itself.
# $Model: a ladder rung, 'gpt-6-luna medium' for codex or an agy model id.
function Invoke-Reader([string]$tool, [string]$prompt, [string]$log, [string]$doing, [string]$EvidenceDir, [string[]]$Images, [string]$Model, [string]$CodexProfile) {
    if ($tool -eq 'codex') {
        $m, $e = $Model -split ' '; $with = "$(if ($CodexProfile) { " -p $CodexProfile" })$(if ($m) { " -m $m" })$(if ($e) { " -c model_reasoning_effort=$e" })"
        $cmd = "codex exec$with -o `"$log.answer`" --sandbox read-only -"; $dir = $Repo
        # Images by relative name, run from the evidence folder: the line stays within cmd's limit.
        if ($EvidenceDir) { $cmd = "codex exec$with -o `"$log.answer`" -C `"$Repo`" --sandbox read-only $(($Images | ForEach-Object { "-i $_" }) -join ' ') -"; $dir = $EvidenceDir }
        $code = Invoke-Agent $cmd $prompt $log ($TimeoutMin * 60) $dir $doing
        if ($code) { Remove-Item "$log.answer" -ErrorAction SilentlyContinue }   # failed: no answer
        return $code
    }
    # agy ignores stdin: the prompt is a file for the run only, not under .git (in a worktree that is a file).
    $file = Join-Path $Repo ".runner-prompt-$('{0:x8}' -f (Get-Random)).md"   # new for every run: a file the repo has is never opened
    $fs = [IO.File]::Open($file, 'CreateNew'); $w = New-Object IO.StreamWriter $fs; $w.Write($prompt); $w.Dispose()
    $cmd = "agy --mode plan --model gemini-4-carbon-high --settings `"$root\prompts\agy-review-settings.json`" --output-format json -p `"Read the file $(Split-Path $file -Leaf) and follow its instructions exactly. Do not write a plan; just answer.`""
    if ($EvidenceDir) { $cmd += " --add-dir `"$EvidenceDir`"" }
    try { foreach ($model in $(if ($Model) { $Model } else { 'gemini-4-carbon-high' }; 'claude-opus-5-5-high')) {
        $code = Invoke-Agent ($cmd -replace 'gemini-4-carbon-high', $model) '' $log ($TimeoutMin * 60) $Repo $doing
        # agy's log can repeat prompt text, so its answer is only the "response" of the result a finished run prints.
        $result = Select-String -Path $log -Pattern '^\{"conversation_id"' | Select-Object -Last 1 | ForEach-Object { $_.Line | ConvertFrom-Json }
        if ($code -eq 0 -and $result.status -eq 'SUCCESS') { [IO.File]::WriteAllText("$log.answer", [string]$result.response); break }   # finished: its words are no limit
        # agy's Claude models have their own quota, separate from Gemini's. Not for evidence: there Gemini is the point.
        if ($EvidenceDir -or $model -like 'claude*' -or -not (Test-LimitHit $log)) { break }
        Say 'AGY GEMINI OUT OF USAGE. TRYING AGY WITH CLAUDE OPUS.'
        Remove-Item $log   # else the Gemini error would make a Claude answer look like a limit hit
    }; return $code } finally { Remove-Item $file -ErrorAction SilentlyContinue }
}
# Investigation before planning, on a non-Claude model, so the planner starts from a short brief instead of spending its own context on exploring. agy first, then codex. Returns the brief, or '' when neither is installed or answers; the planner then investigates by itself.
function Get-Brief([int]$issue, [string]$issueText, [string]$logBase) {
    $prompt = Get-Prompt 'brief' @{ ISSUE = $issue; ISSUE_TEXT = $issueText }
    foreach ($tool in 'agy', 'codex') {
        if (-not (Get-Command $tool -ErrorAction SilentlyContinue)) { continue }
        $log = "$logBase-brief-$tool.log"
        $null = Invoke-Reader $tool $prompt $log 'INVESTIGATING'
        if (-not (Test-Path $log)) { continue }
        $m = [regex]::Matches("$(Get-Content -Raw -Encoding UTF8 "$log.answer" -ErrorAction SilentlyContinue)", '(?ms)^BRIEF-START\s*$(.*?)^BRIEF-END\s*$') | Select-Object -Last 1; Save-Metric 'accept' @{ ok = [bool]($m -and $m.Groups[1].Value.Trim()) }
        if ($m -and $m.Groups[1].Value.Trim()) { Say "$($tool.ToUpper()) INVESTIGATION DONE. PROCEEDING NEXT STEP"; return $m.Groups[1].Value.Trim() }
        if (Test-LimitHit $log) { Say "$($tool.ToUpper()) OUT OF USAGE. TRYING THE NEXT TOOL." }
    }
    ''
}
# Advice for a Claude session: the first of $Rungs (in order) that answers, as @{ who = rung; text }; @{ who = 'timeout' } when one times out (the chain stops there); @{ who = '' } when none answers. A usage limit goes to the next rung; when all are out it waits and goes again, $Retries times.
# Rung: 'agy <model>' | 'codex [model [effort]]' | 'chatgpt <codex profile> [model [effort]]' | 'claude <model> [effort]', in that order.
# $Key: an answer counts only with a "KEY: value" line, as the verdict of a review.
function Invoke-Chain([string]$prompt, [string]$logBase, [string[]]$Rungs, [string]$Key, [int]$Retries = $MaxRetries) {
    $tools = [ordered]@{ agy = 2, 2; codex = 1, 3; chatgpt = 2, 4; claude = 2, 3 }; $last = 0
    $parsed = @(foreach ($r in $Rungs) {
        $t = @($r -split '\s+' | Where-Object { $_ }); $at = @($tools.Keys).IndexOf($t[0])
        if ($at -lt $last -or $t.Count -lt $tools[$at][0] -or $t.Count -gt $tools[$at][1] -or @($t | Where-Object { $_ -notmatch '^[\w.-]+$' })) { throw "Bad rung '$r': use agy <model>, codex [model [effort]], chatgpt <profile> [model [effort]], claude <model> [effort], in that order." }
        $last = $at; @{ tool = $t[0]; t = $t; name = $t -join ' ' }
    })
    for ($pass = 0; $pass -le $Retries; $pass++) {
        $hit = $false; $i = 0
        foreach ($r in $parsed) {
            $i++; $t = $r.t
            if (-not (Get-Command $(if ($r.tool -eq 'chatgpt') { 'codex' } else { $r.tool }) -ErrorAction SilentlyContinue)) { continue }
            $log = "$logBase-p$pass-$i.log"; Remove-Item $log, "$log.answer", "$log.fable" -ErrorAction SilentlyContinue
            $code = switch ($r.tool) {
                'agy' { Invoke-Reader 'agy' $prompt $log 'ADVISING' -Model $t[1] }
                'codex' { Invoke-Reader 'codex' $prompt $log 'ADVISING' -Model ($t[1..2] -join ' ').Trim() }
                'chatgpt' { Invoke-Reader 'codex' $prompt $log 'ADVISING' -CodexProfile $t[1] -Model (@($t | Select-Object -Skip 2) -join ' ') }
                'claude' { & { $MaxRetries = 0; try { $c = Invoke-Claude "$prompt`n`nEnd your final message with one line: ``RESULT: done``." $log $t[1] 'ADVISING' -ViewDir $Repo -Effort $t[2]; Save-Answer $c $log; $c } catch { if ("$_" -notmatch '^Claude still failing') { throw }; 1 } } }
            }
            if ($code -eq -1) { return @{ who = 'timeout' } }
            $text = Get-Content -Raw -Encoding UTF8 "$log.answer" -ErrorAction SilentlyContinue; $ok = [bool]("$text".Trim() -and (-not $Key -or (Get-Result "$log.answer" $Key))); Save-Metric 'accept' @{ ok = $ok }
            if ($ok) { return @{ who = $r.name; text = $text } }
            if (-not (Test-Path "$log.answer") -and ((Test-LimitHit $log) -or (Test-LimitHit "$log.fable"))) { $hit = $true; Say "$($r.name.ToUpper()) OUT OF USAGE. TRYING THE NEXT." }
        }
        if (-not $hit -or $pass -ge $Retries) { break }
        Say "ALL OUT OF USAGE. RETRY IN $RetryWaitMin MIN."; Start-Sleep -Seconds ($RetryWaitMin * 60)
    }
    @{ who = '' }
}
$ladder = @(   # one rung per review round of a plan or a PR: codex and agy, and claude when neither answers; one line per tier, low, medium, high; round 13 is the final verdict
    @{ codex = 'gpt-6-luna low';       agy = 'gemini-4-hydrogen-low';    claude = 'haiku low' }; @{ codex = 'gpt-6-luna medium';    agy = 'gemini-4-hydrogen-medium'; claude = 'haiku medium' }; @{ codex = 'gpt-6-luna high';      agy = 'gemini-4-hydrogen-high';   claude = 'haiku high' }
    @{ codex = 'gpt-6.1-terra low';    agy = 'gemini-4-neon-low';        claude = 'sonnet low' }; @{ codex = 'gpt-6.1-terra medium'; agy = 'gemini-4-neon-medium';     claude = 'sonnet medium' }; @{ codex = 'gpt-6.1-terra high';   agy = 'gemini-4-neon-high';       claude = 'sonnet high' }
    @{ codex = 'gpt-6.2-sol low';      agy = 'gemini-4-neon-low';        claude = 'opus low' }; @{ codex = 'gpt-6.2-sol medium';   agy = 'gemini-4-neon-medium';     claude = 'opus medium' }; @{ codex = 'gpt-6.2-sol high';     agy = 'gemini-4-neon-high';       claude = 'opus high' }
    @{ codex = 'gpt-6.2-astra low';    agy = 'gemini-4-carbon-low';      claude = 'fable low' }; @{ codex = 'gpt-6.2-astra medium'; agy = 'gemini-4-carbon-medium';   claude = 'fable medium' }; @{ codex = 'gpt-6.2-astra high';   agy = 'gemini-4-carbon-high';     claude = 'fable high' }
    @{ claude = 'fable medium' })   # final verdict; fable out: opus (Invoke-Claude)
# One review round. codex and agy (Antigravity) each review alone with the rung's model; agy's Gemini out of usage passes to agy's Claude. One that is not installed, fails or gives no verdict is left out. claude reviews only when neither answered. The stricter verdict wins.
# $Step: 'REVIEWING', 'REVIEW'. Returns @{ verdict = 'accept' | 'minor' | 'major' | ''; reviewer; log; findings (of all who did not accept) }.
function Get-Verdict([string]$prompt, [string]$logBase, [string[]]$Step, [int]$Round = 1) {
    $rung = $ladder[[Math]::Min($Round, 13) - 1]; $got = @(); $log = ''
    foreach ($reviewer in 'codex', 'agy', 'claude') {
        if ($reviewer -eq 'claude' -and $got) { break }
        if (-not $rung[$reviewer] -or -not (Get-Command $reviewer -ErrorAction SilentlyContinue)) { continue }
        $log = "$logBase-$reviewer.log"; $model, $effort = $rung[$reviewer] -split ' '; $name = "$reviewer $($rung[$reviewer])".ToUpper()
        if ($reviewer -eq 'claude') { Save-Answer (Invoke-Claude $prompt $log $model $Step[0] -Effort $effort) $log } else { $null = Invoke-Reader $reviewer $prompt $log $Step[0] -Model $rung[$reviewer] }
        $verdict = Get-Result "$log.answer" 'VERDICT'; Save-Metric 'accept' @{ ok = $verdict -in 'accept', 'minor', 'major' }
        if ($verdict -in 'accept', 'minor', 'major') { $got += @{ verdict = $verdict; name = $name.ToLower(); log = $log } }
        Say $(if ($verdict -eq 'accept') { "$name $($Step[1]) DONE: ACCEPTED" } elseif ($verdict -in 'minor', 'major') { "$name $($Step[1]) DONE: NEED CHANGES ($($verdict.ToUpper()))" }
            elseif (Test-LimitHit $log) { "$name OUT OF USAGE. GOING ON WITHOUT IT." } else { "$name GAVE NO VERDICT. GOING ON WITHOUT IT." })
    }
    $open = @($got | Where-Object { $_.verdict -ne 'accept' })
    @{ verdict = "$(@('major', 'minor', 'accept' | Where-Object { @($got | ForEach-Object { $_.verdict }) -contains $_ })[0])"; reviewer = @($got | ForEach-Object { $_.name }) -join ' and '; log = $log
       findings = ($open | ForEach-Object { "$($_.name):`n$(Get-LogTail "$($_.log).answer")" }) -join "`n`n" }
}
# Major findings become a sub-issue of $parent. The caller works it at once and closes it. Returns its number. shortcut: a run that dies in between leaves it open; the loop then picks it and parks it for lacking criteria.
function New-SubIssue([int]$parent, [string]$title, [string]$findings) {
    $n = [int]((gh issue create --title $title --body-file (Save-Body "Part of #$parent.`n`n$findings")) -split '/')[-1]
    if ($n) { gh api "repos/{owner}/{repo}/issues/$parent/sub_issues" -F "sub_issue_id=$(gh api "repos/{owner}/{repo}/issues/$n" --jq .id)" | Out-Null }
    Say "MAJOR FINDINGS: $(if ($n) { "SUB-ISSUE #$n OPENED, WORKING IT NOW." } else { 'SUB-ISSUE NOT OPENED. FIXING THEM ANYWAY.' })"
    $n
}
function Get-Review([int]$issue, [int]$pr, [string]$issueText, [string]$logBase, [int]$Round = 1) {
    # shortcut: only huge single files are cut; a PR with very many big files can still overflow and get parked.
    Get-Verdict (Get-Prompt 'review' @{ ISSUE = $issue; PR = $pr; ISSUE_TEXT = $issueText; DIFF = Limit-Diff ((gh pr diff $pr) -join "`n") }) $logBase 'REVIEWING', 'REVIEW' -Round $Round
}
# Plan phase for an issue: a read-only investigation writes a brief, a fresh planner posts a
# "## Plan" comment, the round's reviewers accept it or ask for changes. Major: a sub-issue, the planner revises, the next round reviews (12 rounds, then claude's final verdict).
# Minor, or still open after that: the findings go to the implementer. Returns '' to go on, else the reason to park.
# An issue that already carries a "Plan accepted" comment skips the phase (resume, or the owner's own plan).
function Invoke-PlanPhase([int]$issue, [string]$issueText, [string]$logBase) {
    $findings = 'None. This is the first draft.'; $sub = 0
    for ($round = 1; ; $round++) {
        $comments = @((gh issue view $issue --json comments | ConvertFrom-Json).comments | ForEach-Object { [string]$_.body })
        if ($comments | Where-Object { $_ -match '^\s*Plan accepted' }) { return '' }
        if ($round -eq 1) { $brief = Get-Brief $issue $issueText $logBase; if (-not $brief) { $brief = 'None. Investigate the repository yourself.' } }
        $null = Invoke-Claude (Get-Prompt 'plan' @{ ISSUE = $issue; FINDINGS = $findings; BRIEF = $brief }) "$logBase-plan$round.log" 'fable' 'PLANNING', 'PLAN' -ProjectTools
        if ($sub) { gh issue close $sub --comment "Plan of #$issue revised." | Out-Null; $sub = 0 }
        if ((Get-Result "$logBase-plan$round.log" 'RESULT') -eq 'needs-human') { $findings = 'No human will answer. Settle every open question yourself, write the choice and its reason, and finish.'; continue }   # never parks: no owner at night
        $issueNow = gh issue view $issue --json comments | ConvertFrom-Json
        $plan = @($issueNow.comments | ForEach-Object { [string]$_.body } | Where-Object { $_ -match '^\s*## Plan' }) | Select-Object -Last 1
        if (-not $plan) { $findings = 'The last session posted no `## Plan` comment. Post one.'; continue }
        $r = Get-Verdict (Get-Prompt 'plan-review' @{ ISSUE = $issue; ISSUE_TEXT = $issueText; PLAN = $plan }) "$logBase-planreview$round" 'REVIEWING THE PLAN', 'PLAN REVIEW' -Round $round
        if ($r.verdict -eq 'accept') {
            gh issue comment $issue --body "Plan accepted by $($r.reviewer)." | Out-Null
            return ''
        }
        if (-not $r.verdict) { continue }   # no verdict: plan and review again, never park
        $findings = $r.findings
        if ($r.verdict -eq 'minor' -or $round -ge 13) {   # the code review is the gate, so the plan never parks on findings
            gh issue comment $issue --body-file (Save-Body "Plan accepted with open findings from $($r.reviewer). The implementer settles them:`n`n$findings") | Out-Null
            return ''
        }
        $sub = New-SubIssue $issue "Revise the plan of #$issue (review round $round)" $findings
    }
}
# A rejection counts whatever else is missing; an accept counts only with an observation of every file of every item.
function Get-VisualVerdict([string]$log, $items) {
    $verdict = Get-Result "$log.answer" 'VERDICT'; if ($verdict -eq 'accepted') { $verdict = 'accept' } elseif ($verdict -eq 'need') { $verdict = 'reject' }; if ($verdict -in 'reject', 'unverified') { return $verdict }
    if ($verdict -ne 'accept') { if (-not (Test-Path "$log.answer") -and (Test-LimitHit $log)) { return 'unavailable' }; return 'failed' }
    $text = [IO.File]::ReadAllText("$log.answer")
    foreach ($i in $items) {
        $n = $i.n; $files = $i.files
        if ($i.ref -like 'check:*') { $files = ''; if ($text -notmatch "(?im)^\W*PROVES $n\W+yes\b") { return 'unverified' } }
        foreach ($f in $files) { if ($text -notmatch "(?im)^\W*SEEN $n\b.*(?<![\w-])$([regex]::Escape($f))") { return 'incomplete' } }
    }
    'accept'
}
# codex and agy each review alone, claude only when neither can run. All take images only (tests/visual-smoke.ps1), so audio and timing need a passed test. Returns @{ results; findings (for the fixer); park (no honest verdict) }. -Final: only claude opus at xhigh effort judges, and what it cannot verify is a finding, not a park.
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
        else { $null = Invoke-Reader $name $prompt $r.log 'REVIEWING THE EVIDENCE' $dir $images }
        $r.verdict = Get-VisualVerdict $r.log $mine; $r.why = if ($r.verdict -eq 'unavailable') { 'out of usage' }; Save-Metric 'accept' @{ ok = $r.verdict -notin 'failed', 'unavailable', 'incomplete' }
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
