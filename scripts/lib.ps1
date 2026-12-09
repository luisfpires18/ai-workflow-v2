# Helpers for run.ps1. Works on Windows PowerShell 5.1.
function Say([string]$msg) { Write-Host ("[{0}] {1}" -f (Get-Date -Format 'ddd HH:mm'), $msg) }
function Save-Body([string]$text) { $file = [IO.Path]::GetTempFileName(); [IO.File]::WriteAllText($file, $text); $file }   # for gh --body-file: quotes in findings break a command-line argument

# Runs a command line through cmd with $Prompt on stdin; all output is appended to $Log.
# Returns the exit code, or -1 if it ran past $TimeoutSec (the process tree is killed).
# $Doing announces the step, "SONNET IS PLANNING...": Claude by its model, codex and agy by name, anything else as RUNNER.
function Invoke-Agent([string]$CommandLine, [string]$Prompt, [string]$Log, [int]$TimeoutSec, [string]$WorkDir, [string]$Doing = '') {
    if ($Doing) {
        $who = if ($CommandLine -match '^claude.* --model (\S+)|^(codex|agy)\b') { "$($Matches[1])$($Matches[2])" } else { 'runner' }
        Say "$($who.ToUpper()) IS $Doing..."
    }
    $git = Join-Path $WorkDir '.git'; if (Test-Path $git -PathType Leaf) { $git = [IO.Path]::Combine($WorkDir, ((Get-Content $git -First 1) -replace '^gitdir: ')) }   # a worktree: .git is a file naming the real folder
    $events = Join-Path $git 'runner-events.log'; $seen = 0; if (Test-Path $git -PathType Container) { Set-Content $events $null }   # tools append progress lines while it exists
    $in = [IO.Path]::GetTempFileName(); [IO.File]::WriteAllText($in, $Prompt,(New-Object Text.UTF8Encoding $false))
    try {
        $p = Start-Process cmd.exe -ArgumentList "/d /c `"$CommandLine < `"$in`" >> `"$Log`" 2>&1`"" `
            -WorkingDirectory $WorkDir -WindowStyle Hidden -PassThru
        $null = $p.Handle   # without this, ExitCode is empty on PowerShell 5.1
        do {
            $done = $p.WaitForExit(5000)
            Get-Content $events -Encoding UTF8 -ErrorAction SilentlyContinue | Select-Object -Skip $seen | ForEach-Object { Say $_.ToUpper(); $seen++ }
            if (-not $done -and ((Get-Date) - $p.StartTime).TotalSeconds -ge $TimeoutSec) { taskkill /T /F /PID $p.Id | Out-Null; return -1 }
        } until ($done)
        return $p.ExitCode
    } finally { Remove-Item $in, $events -ErrorAction SilentlyContinue }
}

# Value of the last "KEY: value" line in a log ('' if none). Agents end their output with such a line.
function Get-Result([string]$Log, [string]$Key) {
    if (-not (Test-Path $Log)) { return '' }
    $m = Select-String -Path $Log -Pattern ('^[\s*`]*' + $Key + ':\s*([\w-]+)') | Select-Object -Last 1
    if ($m) { $m.Matches[0].Groups[1].Value.ToLower() } else { '' }
}
# A log can hold the echoed prompt (codex), so verdicts are read from $Log.answer: codex writes it itself (-o), others get a copy here.
function Save-Answer([int]$Code, [string]$Log) { if ($Code -eq 0) { Copy-Item $Log "$Log.answer" } }

# True when the end of the log looks like a usage or rate limit, or an API outage.
function Test-LimitHit([string]$Log) {
    if (-not (Test-Path $Log)) { return $false }
    $tail = (Get-Content $Log -Tail 30) -join "`n"
    # An agent that printed its RESULT line finished; limit words above it are its own prose.
    $tail -notmatch '(?m)^RESULT: \w' -and $tail -match '(?i)(usage|session|rate|weekly|5-hour)\s+limit|limit reached|hit your limit|quota reached|overloaded|API Error'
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
    $t = Get-Content -Raw (Join-Path $root "prompts\$name.md")
    $t = $t.Replace('{{RULES}}', (Get-Content -Raw (Join-Path $root 'prompts\rules.md')) + "- End your final message with one line: ``RESULT: done`` or ``RESULT: needs-human``. The runner parses it.`n")
    foreach ($k in $vars.Keys) { $t = $t.Replace("{{$k}}", [string]$vars[$k]) }
    $t
}
