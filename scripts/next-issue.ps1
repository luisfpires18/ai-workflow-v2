# Prints the next issue to work on, or nothing if none is ready. Beside -Running issues, only while all carry the no-dependencies label, and only labeled ones.
# Order: open milestones by due date (no due date last), then by number; issues without a milestone last; lowest issue number first within one.
# Skipped: issues in -Exclude, and issues whose body says "Depends on #N" (or "Blocked by #N") while #N is open. -Milestone (title or number) limits the pick.
param([string]$Repo = (Get-Location).Path, [string]$Milestone = '', [int[]]$Exclude = @(), [int[]]$Running = @())
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'gates.ps1')
Push-Location $Repo
try {
    $issues = Read-Gh { gh issue list --state open --limit 500 --json number,body,milestone,labels }
    if (-not $issues) { return }; $open = @{}; foreach ($i in $issues) { $open[[int]$i.number] = $true }
    $milestones = Read-Gh { gh api "repos/{owner}/{repo}/milestones?state=open&per_page=100" }
    $rank = @{}; $r = 0
    $milestones | Sort-Object @{ e = { if ($_.due_on) { [datetime]$_.due_on } else { [datetime]::MaxValue } } }, number |
        ForEach-Object { $rank[[int]$_.number] = $r++ }
    # A milestone description may list order and dependencies (v1 format):
    #   1. #328 Title (depends on: #325, #331)
    $taskRank = @{}; $taskDeps = @{}
    foreach ($ms in $milestones) {
        $k = 0
        foreach ($t in [regex]::Matches([string]$ms.description, '(?m)^\s*\d+\.\s+#(\d+)\b.*?(?:\(depends on:\s*([^)]*)\))?\s*$')) {
            $id = [int]$t.Groups[1].Value
            $taskRank[$id] = $k++
            $taskDeps[$id] = @([regex]::Matches($t.Groups[2].Value, '#(\d+)') | ForEach-Object { [int]$_.Groups[1].Value })
        }
    }
    # -Milestone matches the number, the full title, or its leading code: "M13" finds "M13: Balance", not "M13.1" or "M130".
    $msPattern = '^' + [regex]::Escape($Milestone) + '(?![\w.])'
    $free = { @($args[0].labels.name) -contains 'no-dependencies' }; if (@($issues | Where-Object { $Running -contains [int]$_.number -and -not (& $free $_) })) { return }
    $candidates = $issues | Where-Object {
        foreach ($dep in $taskDeps[[int]$_.number]) { if ($open[$dep]) { return $false } }
        if ($Milestone -and -not ($_.milestone -and ("$($_.milestone.number)" -eq $Milestone -or $_.milestone.title -match $msPattern))) { return $false }
        if ($Exclude -contains [int]$_.number -or ($Running -and -not (& $free $_))) { return $false }
        # "Depends on #12", or the issue form's "### Depends on" field holding "#12 #15".
        foreach ($m in [regex]::Matches([string]$_.body, '(?i)(?:depends on|blocked by)[:\s]*((?:#\d+[\s,]*)+)')) {
            foreach ($d in [regex]::Matches($m.Groups[1].Value, '#(\d+)')) { if ($open[[int]$d.Groups[1].Value]) { return $false } }
        }
        $true
    } | Sort-Object @{ e = { if ($_.milestone -and $rank.ContainsKey([int]$_.milestone.number)) { $rank[[int]$_.milestone.number] } else { [int]::MaxValue } } },
        @{ e = { if ($taskRank.ContainsKey([int]$_.number)) { $taskRank[[int]$_.number] } else { [int]::MaxValue } } }, number
    if ($candidates) { @($candidates)[0].number }
} finally { Pop-Location }
