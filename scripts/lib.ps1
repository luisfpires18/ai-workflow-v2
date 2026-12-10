# Helpers for run.ps1. Works on Windows PowerShell 5.1.
function Say([string]$msg) { Write-Host ("[{0}] {1}" -f (Get-Date -Format 'ddd HH:mm'), $msg) }
function Save-Body([string]$text) { $file = [IO.Path]::GetTempFileName(); [IO.File]::WriteAllText($file, $text); $file }   # for gh --body-file: quotes in findings break a command-line argument
function Get-GitDir($d) { $g = Join-Path $d '.git'; if (Test-Path $g -PathType Leaf) { $g = [IO.Path]::Combine($d, ((Get-Content $g -First 1) -replace '^gitdir: ')) }; $g }   # a worktree: .git is a file naming the real folder
function Get-Target { $d = gh repo view --json defaultBranchRef -q .defaultBranchRef.name; if ($LASTEXITCODE -eq 0 -and $d) { $dev = git ls-remote --heads origin refs/heads/dev; if ($LASTEXITCODE -eq 0) { if ($dev) { 'dev' } else { $d } } } }   # where work lands: dev when origin has it, else the default branch; nothing when either cannot be asked
# Runs a command line through cmd with $Prompt on stdin; all output is appended to $Log. Returns the exit code, or -1 if it ran past $TimeoutSec (the process tree is killed).
# $Doing announces the step, "SONNET IS PLANNING...": Claude by its model, codex and agy by name, anything else as RUNNER.
function Invoke-Agent([string]$CommandLine, [string]$Prompt, [string]$Log, [int]$TimeoutSec, [string]$WorkDir, [string]$Doing = '') {
    if ($Doing) { $who = if ($CommandLine -match '^claude.* --model (\S+)|^(codex|agy)\b') { "$($Matches[1])$($Matches[2])" } else { 'runner' }; Say "$($who.ToUpper()) IS $Doing..." }
    $git = Get-GitDir $WorkDir
    $events = Join-Path $git 'runner-events.log'; $seen = 0; $own = (Test-Path $git -PathType Container) -and -not (Test-Path $events); if ($own) { Set-Content $events $null }; $pidFile = Join-Path $git 'runner-agent.pid'   # tools append progress lines while it exists; a session that already has the file keeps it
    $in = [IO.Path]::GetTempFileName(); [IO.File]::WriteAllText($in, $Prompt,(New-Object Text.UTF8Encoding $false)); $timedOut = $false; $CommandLine = Start-Metric $CommandLine $Log $WorkDir $TimeoutSec
    try {
        $p = Start-Process cmd.exe -ArgumentList "/d /c `"$CommandLine < `"$in`" >> `"$Log`" 2>&1`"" -WorkingDirectory $WorkDir -WindowStyle Hidden -PassThru
        $null = $p.Handle   # without this, ExitCode is empty on PowerShell 5.1
        if (Test-Path $git -PathType Container) { Set-Content $pidFile $p.Id }   # a killed runner leaves it: the next holder of the folder kills this agent
        do {
            $done = $p.WaitForExit(5000)
            Get-Content $events -Encoding UTF8 -ErrorAction SilentlyContinue | Select-Object -Skip $seen | ForEach-Object { Say $_.ToUpper(); $seen++ }
            if (-not $done -and ((Get-Date) - $p.StartTime).TotalSeconds -ge $TimeoutSec) { taskkill /T /F /PID $p.Id | Out-Null; $timedOut = $true; return -1 }
        } until ($done)
        return $p.ExitCode
    } finally {
        try { if ($script:mx) { $script:mx.code = if ($timedOut) { 'timeout' } elseif ($p.HasExited) { $p.ExitCode } else { 'killed' }; $script:mx.seconds = ([DateTime]::UtcNow - ([DateTime]$script:mx.at).ToUniversalTime()).TotalSeconds; Save-Metric 'end' } } catch {}   # before the kill: killed means not exited
        if ($p -and -not $p.HasExited) { taskkill /T /F /PID $p.Id | Out-Null; $null = $p.WaitForExit(5000) }   # Ctrl+C or a stopped pipeline
        if ($p.HasExited) { Remove-Item $pidFile -ErrorAction SilentlyContinue }
        Remove-Item $in -ErrorAction SilentlyContinue; if ($own) { Remove-Item $events -ErrorAction SilentlyContinue }
    }
}
# Value of the last "KEY: value" line in a log ('' if none). Agents end their output with such a line.
function Get-Result([string]$Log, [string]$Key) {
    if (-not (Test-Path $Log)) { return '' }
    $m = Select-String -Path $Log -Pattern ('^[\s*`]*' + $Key + ':\s*([\w-]+)') | Select-Object -Last 1
    if ($m) { $m.Matches[0].Groups[1].Value.ToLower() } else { '' }
}
# A log can hold the echoed prompt (codex), so verdicts are read from $Log.answer: codex writes it itself (-o), others get a copy here.
function Save-Answer([int]$Code, [string]$Log) { if ($Code -eq 0) { Copy-Item $Log "$Log.answer" } }
function Start-Metric([string]$CommandLine, [string]$Log, [string]$WorkDir, [int]$TimeoutSec) { $script:mx = $null; try { if ($CommandLine -match '^(claude|codex|agy) ' -and (Test-Path "$env:LOCALAPPDATA\ai-analysis\record.py")) { $tool = $Matches[1]; $script:mx = @{ id = "$([guid]::NewGuid())"; cmd = $CommandLine; log = $Log; dir = $WorkDir; timeout = $TimeoutSec; pid = $PID; at = [DateTime]::UtcNow.ToString('o'); from = [long](Get-Item $Log -ErrorAction SilentlyContinue).Length }; Save-Metric 'start'; if ($tool -eq 'claude') { $CommandLine += " --session-id $($script:mx.id)" } } } catch { $script:mx = $null }; $CommandLine }   # metrics: spool files for ai-analysis; nothing may fail a step
function Copy-MetricLog([string]$To) { try { $src = [IO.File]::Open($script:mx.log, 'Open', 'Read', 'ReadWrite'); try { $null = $src.Seek($script:mx.from, 'Begin'); $dst = [IO.File]::Create($To); try { $src.CopyTo($dst) } finally { $dst.Dispose() } } finally { $src.Dispose() } } catch {} }   # what this run added to its log, which a caller may delete or move next
function Save-Metric([string]$Ext, $Data = $script:mx) { try { if (-not $script:mx) { return }; $f = "$env:LOCALAPPDATA\ai-workflow\metrics-spool\$($script:mx.id)"; $null = [IO.Directory]::CreateDirectory((Split-Path $f)); if ($Ext -eq 'end') { Copy-MetricLog "$f.log" }; [IO.File]::WriteAllText("$f.tmp", (ConvertTo-Json $Data)); [IO.File]::Move("$f.tmp", "$f.$Ext.json"); if ($Ext -ne 'start') { Start-Process python "`"$env:LOCALAPPDATA\ai-analysis\record.py`" drain" -WindowStyle Hidden -WorkingDirectory "$env:LOCALAPPDATA\ai-analysis" } } catch {} }
# True when the end of the log looks like a usage or rate limit, or an API outage.
function Test-LimitHit([string]$Log) {
    if (-not (Test-Path $Log)) { return $false }; $tail = (Get-Content $Log -Encoding UTF8 -Tail 30) -join "`n"
    $tail -notmatch '(?m)^RESULT: \w' -and $tail -match '(?i)(usage|session|rate|weekly|5-hour)\s+limit|limit reached|hit your limit|quota reached|overloaded|API Error'   # an agent that printed its RESULT line finished: limit words above it are its own prose
}
function Get-LogTail([string]$Log, [int]$Chars = 6000) {
    if (-not (Test-Path $Log)) { return '' }
    $t = [IO.File]::ReadAllText($Log)   # UTF-8; Get-Content would read agent output as ANSI and garble accents
    if ($t.Length -gt $Chars) { $t.Substring($t.Length - $Chars) } else { $t }
}
# A file's diff over $Max chars (Unity terrain, scenes) is cut to a stub, so the review prompt fits.
function Limit-Diff([string]$diff, [int]$Max = 200000) {
    ([regex]::Split($diff, '(?m)^(?=diff --git )') | ForEach-Object {
        if ($_.Length -le $Max) { $_ } else { "{0}`n[diff omitted: {1} chars, too large to review here]`n" -f ($_ -split "`n")[0], $_.Length }
    }) -join ''
}
# Fills {{KEY}} placeholders; {{RULES}} is the shared hard-rule list.
function Get-Prompt([string]$name, [hashtable]$vars) {
    $t = Get-Content -Raw -Encoding UTF8 (Join-Path $root "prompts\$name.md")
    $t = $t.Replace('{{RULES}}', ((Get-Content -Encoding UTF8 (Join-Path $root 'prompts\rules.md') | Where-Object { $_ -cnotmatch 'BLOCKED:' }) -join "`n") + "`n- End your final message with one line: ``RESULT: done`` or ``RESULT: needs-human``. The runner parses it. Lacking credentials or access is ``needs-human`` too: comment the exact question on the issue.`n")
    foreach ($k in $vars.Keys) { $t = $t.Replace("{{$k}}", [string]$vars[$k]) }
    $t
}
# One fresh Claude session. Waits and retries while a usage limit or API error stops it. $Step is what it is doing and, optionally, what is done when it ends: 'PLANNING', 'PLAN'. Returns the exit code (-1 = timed out).
function Invoke-Claude([string]$prompt, [string]$log, [string]$model, [string[]]$Step, [switch]$ProjectTools, [string]$ViewDir, [string]$Effort) {
    # Lean start (about 8k tokens instead of 59k): no user CLAUDE.md, plugins, hooks, skills or MCP servers.
    $cmd = 'claude -p --permission-mode bypassPermissions --safe-mode --strict-mcp-config --no-chrome --disable-slash-commands --tools Bash,Read,Edit,Write,Grep,Glob'
    # Work sessions in a project that ships its own .claude/settings.json follow that file: its plugins, its .mcp.json, and the account's connectors minus the project's deniedMcpServers. No user settings.
    # Not --strict-mcp-config here: it also removes connectors (LorEvolve and the like).
    if ($ProjectTools -and (Test-Path (Join-Path $Repo '.claude\settings.json'))) {
        $cmd = 'claude -p --permission-mode bypassPermissions --setting-sources project --no-chrome'
    }
    if ($ViewDir) { $cmd = $cmd.Replace('Bash,Read,Edit,Write,Grep,Glob', 'Read,Grep,Glob') + " --add-dir `"$ViewDir`"" }   # evidence review: read only
    if ("$model$Effort" -match '[&|<>^%"\s]') { throw "Bad model or effort: $model $Effort" }; if ($model) { $cmd += " --model $model" + $(if ($model -eq 'fable') { ' --fallback-model opus' }) + $(if ($Effort) { " --effort $Effort" }) }
    for ($try = 0; $try -le $MaxRetries; $try++) {
        $code = Invoke-Agent $cmd $prompt $log ($TimeoutMin * 60) $Repo $Step[0]
        if ($code -eq -1) { Say "$("$model".ToUpper()) TIMED OUT AFTER $TimeoutMin MIN."; return $code }
        if ($code -eq 0 -and -not (Test-LimitHit $log)) {
            if ($Step[1]) { Say "$("$model".ToUpper()) $($Step[1]) DONE. PROCEEDING NEXT STEP" }
            return $code
        }
        if ($model -eq 'fable') { Say 'FABLE UNAVAILABLE. SWITCHING TO OPUS.'; Move-Item $log "$log.fable" -Force -ErrorAction SilentlyContinue; $model = 'opus'; $cmd = $cmd.Replace(' --model fable --fallback-model opus', ' --model opus') -replace ' --effort \S+', ' --effort xhigh'; $try--; continue }
        if ($try -lt $MaxRetries) {
            Say "$("$model".ToUpper()) STOPPED (EXIT $code, LIMIT OR API ERROR). RETRY IN $RetryWaitMin MIN. LOG: $log"
            Start-Sleep -Seconds ($RetryWaitMin * 60)
        }
    }
    throw "Claude still failing after $MaxRetries retries. Last log: $log"
}
