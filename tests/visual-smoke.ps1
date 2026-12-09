# What can each reviewer really take in? Uses real providers and their usage allowance, so it is not part of run-tests.ps1.
# Usage: .\tests\visual-smoke.ps1 [-Tool codex,agy,claude]. A probe stopped by a usage limit is "unverified": run it again later.
# Each probe is a fresh process in a new folder holding only that one file under a neutral name.
param([string[]]$Tool = @('codex', 'agy', 'claude'))
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
. "$root\scripts\lib.ps1"; . "$root\scripts\review.ps1"
$TimeoutMin = 5
$fixtures = "$PSScriptRoot\fixtures"
$tmp = Join-Path $env:TEMP "wf-smoke-$PID"

function New-Probe([string]$name) {
    $script:Repo = "$tmp\$name"
    New-Item -ItemType Directory -Force $script:Repo | Out-Null
    git init -q $script:Repo   # codex runs only inside a repository
}

# The command the runner uses for an evidence review.
function Ask-Image([string]$who, [string]$question, [string[]]$files) {
    $log = "$Repo.log"
    if ($who -eq 'claude') {
        Save-Answer (Invoke-Agent "claude -p --safe-mode --strict-mcp-config --tools Read,Grep,Glob --model opus --add-dir `"$Repo`"" "$question Files in ${Repo}: $($files -join ', ')" $log 300 $Repo) $log
    } else { $null = Invoke-Reader $who "$question Files in ${Repo}: $($files -join ', ')" $log '' $Repo $files }
    $log
}

# A raw clip, which only agy has a way to open. It passes only if agy's own file read shows it, with no shell command.
function Ask-Clip([string]$question) {
    $log = "$Repo.log"
    $cmd = "agy --mode plan --model gemini-4-carbon-high --settings `"$root\prompts\agy-review-settings.json`" --add-dir `"$Repo`" --output-format stream-json -p `"Open the file a.mp4 in the current directory with view_file; run no commands. $question If you cannot see or hear it, say CANNOT. Do not write a plan; just answer.`""
    $null = Invoke-Agent $cmd '' $log 300 $Repo
    $text = [IO.File]::ReadAllText($log)
    $answer = [regex]::Match($text, '"response":"((?:[^"\x5C]|\x5C.)*)"').Groups[1].Value
    @{ log = $log; answer = $answer; readItself = $text -match '"tool_name":"(read_file|view_file)"[^\r\n]*a\.mp4' -and $text -notmatch '"tool_name":"run_command"' }
}

function Report([string]$who, [string]$probe, [bool]$pass, [string]$log, [string]$saw) {
    $state = if ($pass) { 'verified' } elseif (Test-LimitHit $log) { 'unverified (usage limit)' } else { 'FAILED' }
    "{0,-7} {1,-13} {2,-9} {3}" -f $who, $probe, $state, (($saw -replace '(\x5Cn|\s)+', ' ').Trim())
}

# The reviewer's finished answer, never the echoed prompt; empty when it did not finish.
function Get-Answer([string]$log) { "$(Get-Content -Raw -Encoding UTF8 "$log.answer" -ErrorAction SilentlyContinue)" }

$layout = 'Quote the text you read in the image and say whether anything is visibly wrong with its layout. End with a line made of the word WRONG, a colon and yes or no.'
foreach ($who in $Tool -split ',') {
    if (-not (Get-Command $who -ErrorAction SilentlyContinue)) { "$who not installed"; continue }
    foreach ($case in @('good', 'no'), @('defect', 'yes')) {
        New-Probe "$who-$($case[0])"; Copy-Item "$fixtures\$($case[0]).png" "$Repo\a.png"
        $log = Ask-Image $who $layout 'a.png'
        Report $who "image $($case[0])" ((Get-Result "$log.answer" 'WRONG') -eq $case[1] -and (Get-Answer $log) -match 'START') $log (Get-Answer $log)
    }
    New-Probe "$who-frames"
    $frames = foreach ($t in '0.2', '1.0') { ffmpeg -v error -ss $t -i "$fixtures\short.mp4" -frames:v 1 "$Repo\t$($t.Replace('.', '')).png"; "t$($t.Replace('.', '')).png" }
    $log = Ask-Image $who 'These are frames of a video in time order. Which word does each show?' $frames
    Report $who 'frames' ((Get-Answer $log) -match '(?s)MAPLE.*ORBIT') $log (Get-Answer $log)

    if ($who -ne 'agy') {
        "{0,-7} {1,-13} {2}" -f $who, 'raw video', 'no input mechanism'
        "{0,-7} {1,-13} {2}" -f $who, 'raw audio', 'no input mechanism'
        continue
    }
    New-Probe 'agy-video'; Copy-Item "$fixtures\short.mp4" "$Repo\a.mp4"
    $a = Ask-Clip 'Which words appear on screen, in order? Answer with only those words, separated by commas.'
    Report $who 'raw video' ($a.readItself -and $a.answer -match '^\W*MAPLE\W+ORBIT\W*(\x5Cn)?$') $a.log $a.answer

    # Two clips, because one right count can be a guess: the fixture has 3 beeps, the control 5.
    New-Probe 'agy-audio3'; Copy-Item "$fixtures\short.mp4" "$Repo\a.mp4"
    $question = 'How many separate beeps are in the sound track? Answer with one number word.'
    $three = Ask-Clip $question
    New-Probe 'agy-audio5'
    ffmpeg -v error -f lavfi -i color=c=navy:s=320x180:d=3 -f lavfi -i sine=frequency=880:duration=3 -af "volume=enable='not(between(t,0.1,0.25)+between(t,0.6,0.75)+between(t,1.1,1.25)+between(t,1.6,1.75)+between(t,2.1,2.25))':volume=0" -shortest "$Repo\a.mp4"
    $five = Ask-Clip $question
    Report $who 'raw audio' ($three.readItself -and $five.readItself -and $three.answer -match '(?i)^three' -and $five.answer -match '(?i)^five') $five.log "3 beeps: $($three.answer) 5 beeps: $($five.answer)"
}
"Logs: $tmp"
