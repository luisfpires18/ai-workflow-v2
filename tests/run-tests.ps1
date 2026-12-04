# Offline self-check: .\tests\run-tests.ps1  (no GitHub, no agents needed)
$ErrorActionPreference = 'Stop'
$scripts = Join-Path (Split-Path $PSScriptRoot -Parent) 'scripts'
. (Join-Path $scripts 'lib.ps1')
$fail = 0
function Check([string]$name, $actual, $expected) {
    if ("$actual" -eq "$expected") { Write-Host "ok   $name" }
    else { Write-Host "FAIL ${name}: got '$actual', expected '$expected'"; $script:fail++ }
}

# --- next-issue.ps1 against a fake gh ---
$global:issuesJson = ''
$global:milestonesJson = '[{"number":1,"title":"Later","due_on":"2027-02-01T00:00:00Z"},{"number":2,"title":"Sooner","due_on":"2027-01-01T00:00:00Z"}]'
function gh { if ("$args" -match 'issue list') { $global:issuesJson } else { $global:milestonesJson } }
function Next([string]$m = '') { & (Join-Path $scripts 'next-issue.ps1') -Repo $PSScriptRoot -Milestone $m }

$global:issuesJson = '[
 {"number":1,"body":"","labels":[],"milestone":{"number":1,"title":"Later"}},
 {"number":2,"body":"","labels":[{"name":"needs-human"}],"milestone":{"number":2,"title":"Sooner"}},
 {"number":3,"body":"Depends on #2","labels":[],"milestone":{"number":2,"title":"Sooner"}},
 {"number":4,"body":"depends on #99","labels":[],"milestone":{"number":2,"title":"Sooner"}},
 {"number":5,"body":"","labels":[],"milestone":null}
]'
Check 'earliest milestone first, skips parked and dependants of open issues' (Next) 4
Check 'milestone filter by title' (Next 'Later') 1
Check 'milestone filter by number' (Next '1') 1
$global:issuesJson = '[{"number":7,"body":"","labels":[{"name":"blocked"}],"milestone":null}]'
Check 'nothing ready' (Next) ''
$global:issuesJson = '[]'
Check 'no issues' (Next) ''
Remove-Item function:gh

# --- lib.ps1 ---
$log = Join-Path $env:TEMP "wf-test-$PID.log"
Set-Content $log "prompt echo`nVERDICT: reject`nfindings`n**VERDICT: Accept**`ntokens used"
Check 'last verdict wins' (Get-Result $log 'VERDICT') 'accept'
Check 'missing key' (Get-Result $log 'RESULT') ''
Check 'no limit' (Test-LimitHit $log) $false
Add-Content $log "You've hit your session limit - resets 3pm"
Check 'limit detected' (Test-LimitHit $log) $true

Remove-Item $log
Check 'stdin reaches the command, exit code returned' (Invoke-Agent 'findstr hello' "hello agent" $log 30 $env:TEMP) 0
Check 'output lands in the log' ((Get-Content -Raw $log).Trim()) 'hello agent'
Check 'failing command' (Invoke-Agent 'findstr nomatch' "hello" $log 30 $env:TEMP) 1
Check 'timeout kills the process' (Invoke-Agent 'ping -n 60 127.0.0.1' '' $log 2 $env:TEMP) -1
Start-Sleep 1   # the killed process releases the log a moment later
Remove-Item $log

# --- hooks/file_size.py ---
$hook = Join-Path (Split-Path $PSScriptRoot -Parent) 'hooks\file_size.py'
function Hook($toolInput) {
    $json = @{ tool_name = 'x'; tool_input = $toolInput } | ConvertTo-Json -Compress
    $in = Join-Path $env:TEMP "wf-hook-$PID.json"
    [IO.File]::WriteAllText($in, $json)
    $null = cmd /c "python `"$hook`" < `"$in`" 2>nul"
    $code = $LASTEXITCODE; Remove-Item $in; $code
}
$big = Join-Path $env:TEMP "wf-big-$PID.py"
Set-Content $big ((1..610 | ForEach-Object { "line$_" }) -join "`n")
$new = Join-Path $env:TEMP "wf-new-$PID.py"
Check 'hook: new file of 601 lines blocked' (Hook @{ file_path = $new; content = ("x`n" * 601) }) 2
Check 'hook: new file of 600 lines allowed' (Hook @{ file_path = $new; content = ("x`n" * 600) }) 0
Check 'hook: data file exempt' (Hook @{ file_path = "$new.json"; content = ("x`n" * 900) }) 0
Check 'hook: long file may be edited without growing' (Hook @{ file_path = $big; old_string = 'line5'; new_string = 'five' }) 0
Check 'hook: long file may not grow' (Hook @{ file_path = $big; old_string = 'line5'; new_string = "a`nb" }) 2
Remove-Item $big

# --- run.ps1 parses ---
$errs = $null
$null = [System.Management.Automation.Language.Parser]::ParseFile((Join-Path $scripts 'run.ps1'), [ref]$null, [ref]$errs)
Check 'run.ps1 has no syntax errors' $errs.Count 0
$null = [System.Management.Automation.Language.Parser]::ParseFile((Join-Path $scripts 'review.ps1'), [ref]$null, [ref]$errs)
Check 'review.ps1 has no syntax errors' $errs.Count 0
$root = Split-Path $PSScriptRoot -Parent
$used = [regex]::Matches((Get-Content -Raw (Join-Path $scripts 'run.ps1')) + (Get-Content -Raw (Join-Path $scripts 'review.ps1')), "(?:Get-Prompt '|prompt = ')([\w-]+)'") | ForEach-Object { $_.Groups[1].Value } | Sort-Object -Unique
Check 'every prompt the runner names exists' (@($used | Where-Object { -not (Test-Path (Join-Path $root "prompts\$_.md")) }) -join ',') ''

if ($fail) { Write-Host "$fail failed"; exit 1 } else { Write-Host 'all passed' }
