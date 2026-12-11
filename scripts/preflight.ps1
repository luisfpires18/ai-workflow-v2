# Milestone preflight, run before any agent starts. Prints one line per open issue in scope that is not ready; nothing when all are.
#   #N missing-criteria        everything else is fine: the orchestrator may write the criteria from the issue's own scope
#   #N invalid: <reasons>      leave it out of the run
# Checked: body not empty (issue-form bodies: Type, Size, Risk and Goal filled), dependencies exist and are not circular, no conflicting labels, acceptance criteria.
# Not checked: dependencies listed only in a milestone description.
param([string]$Repo = (Get-Location).Path, [string]$Milestone = '')
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'gates.ps1')
Push-Location $Repo
try {
    $all = gh issue list --state all --limit 1000 --json number,state,body,labels,milestone | ConvertFrom-Json
    $state = @{}; $deps = @{}
    foreach ($i in $all) {
        $state[[int]$i.number] = $i.state
        $deps[[int]$i.number] = @(foreach ($m in [regex]::Matches([string]$i.body, '(?i)(?:depends on|blocked by)[:\s]*((?:#\d+[\s,]*)+)')) { foreach ($d in [regex]::Matches($m.Groups[1].Value, '#(\d+)')) { [int]$d.Groups[1].Value } })
    }
    # True when $n can reach itself through open issues.
    function Test-Cycle([int]$n) {
        $seen = @{}; $todo = [Collections.Queue]::new(); $todo.Enqueue($n)
        while ($todo.Count) {
            foreach ($d in $deps[[int]$todo.Dequeue()]) {
                if ($d -eq $n) { return $true }
                if ($state[$d] -eq 'OPEN' -and -not $seen[$d]) { $seen[$d] = 1; $todo.Enqueue($d) }
            }
        }
        $false
    }
    $msPattern = '^' + [regex]::Escape($Milestone) + '(?![\w.])'
    foreach ($i in $all | Where-Object { $_.state -eq 'OPEN' -and (-not $Milestone -or ($_.milestone -and ("$($_.milestone.number)" -eq $Milestone -or $_.milestone.title -match $msPattern))) }) {
        $n = [int]$i.number; $body = [string]$i.body; $labels = @($i.labels.name); $why = @()
        if (-not $body.Trim()) { $why += 'empty body' }
        elseif ($body -match '(?m)^###\s') { foreach ($f in 'Type', 'Size', 'Risk', 'Goal') { if (-not (Get-BodyField $body $f)) { $why += "$f is empty" } } }
        foreach ($d in $deps[$n]) { if (-not $state.ContainsKey($d)) { $why += "depends on unknown #$d" } }
        if (Test-Cycle $n) { $why += 'circular dependency' }
        if ($labels -contains 'no-dependencies' -and ($deps[$n].Count -or $labels -contains 'blocked')) { $why += 'labels conflict: no-dependencies with a dependency or blocked' }
        if ($why) { "#$n invalid: $($why -join '; ')" }
        elseif (-not (Test-HasCriteria $body) -and (Get-BodyField $body 'Type') -notmatch '(?i)investigation') { "#$n missing-criteria" }
    }
} finally { Pop-Location }
