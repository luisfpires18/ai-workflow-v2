# One read-only answer from external agents, for a Claude session that decides when to ask and what to do with it. Picks no model, decides nothing.
# Usage: powershell -File agent.ps1 -PromptFile f -Rungs 'agy <model>;codex [model [effort]];chatgpt <codex profile> [model [effort]];claude <model> [effort]' [-Key VERDICT]
# Prints the answer, then AGENT: <rung> (exit 0) | AGENT: timeout (exit 2) | AGENT: none (exit 1). The answer is advice, not a RESULT line of the caller.
param(
    [string]$PromptFile = $(throw '-PromptFile is required'),
    [string]$Rungs = $(throw '-Rungs is required: the ordered list of agents, separated by ;'),
    [string]$Key = '',
    [string]$Repo = (Get-Location).Path,
    [double]$TimeoutMin = 120,
    [int]$RetryWaitMin = 15,
    [int]$MaxRetries = 60
)
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
. (Join-Path $PSScriptRoot 'lib.ps1'); . (Join-Path $PSScriptRoot 'review.ps1')
$dir = Join-Path $env:TEMP "ai-workflow-agent-$PID"; New-Item -ItemType Directory -Force $dir | Out-Null
$r = Invoke-Chain (Get-Content -Raw -Encoding UTF8 $PromptFile) "$dir\agent" ($Rungs -split ';') $Key
if ($r.text) { $r.text.TrimEnd() }
if ($r.who -eq 'timeout') { 'AGENT: timeout'; exit 2 } elseif ($r.who) { "AGENT: $($r.who)" } else { 'AGENT: none'; exit 1 }
