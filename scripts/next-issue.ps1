# Prints the number of the next issue to work on, or nothing if none is ready.
# Order: open milestones by due date (no due date last), then by number; issues without a milestone last.
# Within a milestone: lowest issue number first.
# Skipped: issues labelled blocked / needs-human / wip / epic, and issues whose body says
# "Depends on #N" (also "Blocked by #N") while #N is still open.
# -Milestone (title or number) limits the pick to that milestone.
param([string]$Repo = (Get-Location).Path, [string]$Milestone = '')
$ErrorActionPreference = 'Stop'
Push-Location $Repo
try {
    $skip = @('blocked', 'needs-human', 'wip', 'epic')
    $issues = gh issue list --state open --limit 500 --json number,body,labels,milestone | ConvertFrom-Json
    if (-not $issues) { return }
    $open = @{}; foreach ($i in $issues) { $open[[int]$i.number] = $true }

    $milestones = gh api "repos/{owner}/{repo}/milestones?state=open&per_page=100" | ConvertFrom-Json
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
    $candidates = $issues | Where-Object {
        foreach ($dep in $taskDeps[[int]$_.number]) { if ($open[$dep]) { return $false } }
        if ($Milestone -and -not ($_.milestone -and ("$($_.milestone.number)" -eq $Milestone -or $_.milestone.title -match $msPattern))) { return $false }
        $names = @($_.labels | ForEach-Object { $_.name })
        if ($names | Where-Object { $skip -contains $_ }) { return $false }
        # "Depends on #12", or the issue form's "### Depends on" field holding "#12 #15".
        foreach ($m in [regex]::Matches([string]$_.body, '(?i)(?:depends on|blocked by)[:\s]*((?:#\d+[\s,]*)+)')) {
            foreach ($d in [regex]::Matches($m.Groups[1].Value, '#(\d+)')) { if ($open[[int]$d.Groups[1].Value]) { return $false } }
        }
        $true
    } | Sort-Object @{ e = { if ($_.milestone -and $rank.ContainsKey([int]$_.milestone.number)) { $rank[[int]$_.milestone.number] } else { [int]::MaxValue } } },
        @{ e = { if ($taskRank.ContainsKey([int]$_.number)) { $taskRank[[int]$_.number] } else { [int]::MaxValue } } }, number

    if ($candidates) { @($candidates)[0].number }
} finally { Pop-Location }
