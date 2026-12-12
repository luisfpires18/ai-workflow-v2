# Issue reading and lint: gh JSON, form fields, criteria, dependencies, milestones. Changes with the issue format, not with the merge gate.
# gh JSON; a failed gh throws instead of reading as "nothing there". The reset covers a gh that sets no exit code (test fakes).
function Read-Gh([scriptblock]$cmd) {
    $global:LASTEXITCODE = 0; $out = & $cmd
    if ($LASTEXITCODE) { throw "gh failed (exit $LASTEXITCODE): $("$cmd".Trim())" }
    $out | ConvertFrom-Json
}
# Value under a "### Name" heading of an issue-form body ('' if absent or left empty).
function Get-BodyField([string]$body, [string]$name) {
    $m = [regex]::Match($body, "(?im)^###\s*$name[^\r\n]*\r?\n+\s*([^\r\n#][^\r\n]*)")
    if ($m.Success -and $m.Groups[1].Value -notmatch '^_No response_') { $m.Groups[1].Value.Trim() } else { '' }
}
# -Milestone matches the number, the full title, or its leading code: "M13" finds "M13: Balance", not "M13.1" or "M130".
function Get-MsPattern([string]$milestone) { '^' + [regex]::Escape($milestone) + '(?![\w.])' }
# Numbers after "Depends on" / "Blocked by", or in the issue form's "### Depends on" field ("#12 #15").
function Get-DependsOn([string]$body) { foreach ($m in [regex]::Matches($body, '(?i)(?:depends on|blocked by)[:\s]*((?:#\d+[\s,]*)+)')) { foreach ($d in [regex]::Matches($m.Groups[1].Value, '#(\d+)')) { [int]$d.Groups[1].Value } } }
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
