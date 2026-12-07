# PR loop and visual gate with fakes: no GitHub, no agents. Dot-sourced by run-tests.ps1 (uses Check, $scripts).
. (Join-Path $scripts 'lib.ps1'); . (Join-Path $scripts 'review.ps1'); . (Join-Path $scripts 'gates.ps1')

# --- the PR loop ---
function gh { $global:calls += "$args"; $global:LASTEXITCODE = 0 }
function Say { }; function Start-Sleep { }; function Leave-Branch { }
function Invoke-Checks { $global:checks }
function Invoke-Agent { 0 }
function Get-Review { $v, $global:verdicts = $global:verdicts; @{ verdict = $v; reviewer = 'codex'; log = 'l' } }
function Invoke-Claude { $global:fixes++ }
function Get-Issue { @{ labelNames = @() } }
function New-SubIssue { $global:calls += 'sub-issue'; 7 }
function Get-LogTail { 'F' }
function Get-Prompt { 'p' }
function Loop([string[]]$verdicts = 'accept', [string[]]$labels = @(), [string]$failing = '') {
    $global:calls = @(); $global:fixes = 0; $global:verdicts = $verdicts; $global:checks = $failing
    Invoke-PrLoop 1 5 @{ labelNames = $labels } @{ review = $true; fix = 2 } 'sonnet' 'text' 'base'
}
function Merges { @($global:calls -match '^pr merge').Count }

Check 'loop: accept returns no reason' (Loop) ''
Check 'loop: accept merges once' (Merges) 1
Check 'loop: major then accept merges' "$(Loop 'major', 'accept')|$(Merges)" '|1'
Check 'loop: major opens a sub-issue and calls the fixer' "$(@($global:calls -eq 'sub-issue').Count)|$global:fixes" '1|1'
Check 'loop: minor is fixed once without a new review' "$(Loop 'minor', 'never')|$global:fixes|$(Merges)|$($global:verdicts)" '|1|1|never'
Check 'loop: failing checks park after the fix cap' "$((Loop -failing 'boom') -match 'after 2 fix rounds')|$global:fixes|$(Merges)" 'True|2|0'
Check 'loop: high risk waits for the owner' "$(Loop -labels 'risk:high')|$(Merges)|$(@($global:calls -match 'add-label needs-human').Count)" '|0|1'
