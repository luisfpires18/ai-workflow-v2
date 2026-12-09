# What a Claude session runs before a merge, in the issue's own worktree (it checks out issue-N there).
# Usage: .\scripts\gate.ps1 -Issue N -Pr P [-TriageLog f] [-Verdict f -Digest d -Merge]; last line GATE: passed|merged|failed|timeout|evidence.
# Without -Merge it prints HEAD:, DIGEST:, EVIDENCE: and the items for the visual-tester.
param([Parameter(Mandatory)][int]$Issue, [Parameter(Mandatory)][int]$Pr, [string]$TriageLog, [string]$Verdict, [string]$Digest, [switch]$Merge)
$ErrorActionPreference = 'Stop'; $Repo = (Get-Location).Path; $TimeoutMin = 120
foreach ($f in 'lib', 'review', 'gates', 'evidence') { . (Join-Path $PSScriptRoot "$f.ps1") }
$default = gh repo view --json defaultBranchRef -q .defaultBranchRef.name
if ($LASTEXITCODE -ne 0 -or -not $default) { throw 'No GitHub remote for this folder.' }
$logDir = Join-Path $env:LOCALAPPDATA ("ai-workflow\logs\" + (Split-Path $Repo -Leaf)); $null = New-Item -ItemType Directory -Force $logDir; $base = "$logDir\gate-issue-$Issue-$(Get-Date -Format 'yyyyMMdd-HHmmss')"
if ($TriageLog) { Copy-Item $TriageLog "$base-triage.log" }   # none: evidence is required
Add-EvidenceExclude $Repo; $r = Invoke-MergeGate $Issue $Pr $base $Verdict $Digest -Merge:$Merge
Write-Host $r.text; Write-Host "GATE: $($r.word)"
exit [int]($r.word -notin 'passed', 'merged')
