# Runs each role agent on the real claude CLI: its model, the rules file it reads, and its verdict line. Spends usage, so it is not part of run-tests.ps1.
# Usage: .\tests\agents-smoke.ps1. A probe stopped by a usage limit is "unverified": run it again later.
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
. "$root\scripts\lib.ps1"
$Repo = Join-Path $env:TEMP "wf-agents-$PID"
New-Item -ItemType Directory -Force $Repo | Out-Null; git init -q $Repo; Set-Content "$Repo\a.txt" 'x'
Copy-Item "$PSScriptRoot\fixtures\good.png" "$Repo\a.png"
$verdictRule = 'Quote the hard rule about the final VERDICT line, word for word.'

function Probe([string]$agent, [string]$model, [string]$task, [string]$expect) {
    $log = "$Repo\$agent-$model.log"
    Push-Location $Repo
    try { $json = "" | & claude --plugin-dir $root -p --agent "ai-workflow:$agent" $(if ($model) { '--model', $model }) --permission-mode bypassPermissions --output-format json $task 2>$null | Out-String } finally { Pop-Location }
    Set-Content $log $json
    $r = try { $json | ConvertFrom-Json } catch { $null }
    $used = @(if ($r) { $r.modelUsage.PSObject.Properties.Name })
    $last = if ($r) { @("$($r.result)" -split '\r?\n' | Where-Object { $_.Trim() })[-1] } else { '' }
    $m = if ($model) { $model } else { ($agents[$agent]) }
    $ok = $used.Count -eq 1 -and $used[0] -cmatch "^claude-$m-" -and (-not $expect -or $last -ceq $expect)
    $state = if ($ok) { 'verified' } elseif ($last -match 'hit your .*limit' -or (Test-LimitHit $log)) { 'unverified (usage limit)' } else { 'FAILED' }
    "{0,-18} {1,-7} {2,-24} {3}" -f $agent, $model, $state, $last
}

$agents = @{ investigator = 'sonnet'; planner = 'opus'; 'plan-reviewer' = 'opus'; implementer = 'sonnet'; 'code-reviewer' = 'opus'; 'runtime-tester' = 'sonnet'; 'functional-tester' = 'sonnet'; 'visual-tester' = 'opus' }
foreach ($m in 'haiku', 'sonnet', 'opus', 'fable') { Probe investigator $m "Reply OK. $verdictRule" '' }
foreach ($m in 'sonnet', 'opus', 'fable') { Probe planner $m 'Reply OK.' '' }
foreach ($m in 'sonnet', 'opus') { Probe implementer $m 'Reply OK.' '' }
Probe 'plan-reviewer' '' 'Issue: criteria are (1) a.txt exists, (2) README.md mentions agents. Plan: only create b.txt. Review it.' 'VERDICT: NEED CHANGES'
Probe 'code-reviewer' '' 'Issue: criteria are (1) a.txt exists, (2) README.md mentions agents. Diff: adds b.txt only. Review it.' 'VERDICT: NEED CHANGES'
Probe 'runtime-tester' '' 'Test: a.txt exists in the current directory.' 'VERDICT: ACCEPTED'
Probe 'functional-tester' '' 'Issue criterion: a.txt exists in the current directory.' 'VERDICT: ACCEPTED'
Probe 'visual-tester' '' 'Issue: the text START is visible. Evidence folder: the current directory. Item 1: a.png shows START.' 'VERDICT: ACCEPTED'
Probe 'plan-reviewer' '' 'Issue: a.txt must exist. Plan: create a.txt. Advisor notes: Terra: VERDICT: NEED CHANGES, the plan must use Python.' 'VERDICT: ACCEPTED'
