# A Claude session holds one issue's worktree and lock until it releases them or dies. claim.ps1 -Issue N prints WORKTREE: <path>; -Release frees it. -Hold and -Log are internal: the process that keeps the lock.
param([Parameter(Mandatory)][int]$Issue, [switch]$Release, [string]$Hold, [string]$Log)
$ErrorActionPreference = 'Stop'; foreach ($f in 'lib', 'gates', 'evidence', 'worktree') { . (Join-Path $PSScriptRoot "$f.ps1") }
$source = Split-Path (Resolve-Path (git rev-parse --path-format=absolute --git-common-dir)).Path -Parent; Push-Location $source; $key = "issue-$Issue"; $Repo = ''; $dir = "$source-$key"
$logDir = Join-Path $env:LOCALAPPDATA ("ai-workflow\logs\" + (Split-Path $source -Leaf)); $null = New-Item -ItemType Directory -Force $logDir
function Get-Id($p) { $x = Get-Process -Id ($p -replace '@.*') -EA 0; if ($x) { "$($x.Id)@$($x.StartTime.Ticks)" } }
function Get-Session { $w = Get-CimInstance Win32_Process -Filter "ProcessId=$PID"; while ($w) { if ($w.Name -eq 'claude.exe') { return Get-Id $w.ProcessId }; $n = Get-CimInstance Win32_Process -Filter "ProcessId=$($w.ParentProcessId)"; $w = if ($n -and $n.CreationDate -le $w.CreationDate) { $n } } }
function Close-Claim($lock) {   # in the worktree: stop what runs there, commit to the issue branch only, free the lock
    $g = Get-GitDir $Repo; Remove-Item "$g\runner-claim", "$g\runner-release" -EA 0; Stop-Orphan 'runner-launcher.pid'; Stop-Orphan; $b = "$(git symbolic-ref -q --short HEAD)"
    if ($b -ne $key -and ($b -or -not (git branch -r --contains HEAD))) { Say "WORKTREE KEPT, IT IS ON '$b', NOT ${key}: $Repo"; Pop-Location; $script:Repo = '' }; Exit-Worktree $lock; if (-not (Test-Path $dir)) { Say "#$Issue RELEASED" } }
function Wait-Claim($h, $log, $sec) {   # 0 once the holder printed WORKTREE:, else its exit code; past $sec the holder is killed
    for ($t = 0; $t -lt $sec * 2; $t++) { $up = (Get-Content $log -EA 0) -match '^WORKTREE: '; if ($up -or $h.HasExited) { Get-Content $log | Write-Host; if ($up) { return 0 } else { return $h.ExitCode } }; Start-Sleep -Milliseconds 500 }
    taskkill /T /F /PID $h.Id | Out-Null; $h.WaitForExit(); Say "#${Issue}: CLAIM TIMED OUT, NOTHING HELD"; 1 }
if ($Hold) {
    if ((Get-Session) -ne $Hold) { exit 1 }; $lock = Lock-Work $key; if (-not $lock) { Say "#$Issue IS RUNNING IN ANOTHER SESSION."; exit 0 }
    $default = gh repo view --json defaultBranchRef -q .defaultBranchRef.name; $b = if (Test-Path $dir) { "$(git -C $dir symbolic-ref -q --short HEAD)" }
    if ($LASTEXITCODE -ne 0 -or -not $default -or ($b -and $b -ne $key -and (git -C $dir status --porcelain))) { Say "#$Issue NOT CLAIMED: NO GITHUB REMOTE, OR $dir IS DIRTY ON '$b', NOT ${key}."; Unlock-Work $lock; exit 1 }
    git fetch origin --quiet; Add-EvidenceExclude $source; if (Test-Path $dir) { $Repo = $dir; Stop-Orphan 'runner-launcher.pid' }
    try {
        $why = Enter-Worktree $key; if ($why) { Say $why; exit 1 }; $me = Get-Id $PID; $g = Get-GitDir $Repo; Set-Content "$g\runner-claim" "$me $Hold $Log"; Write-Host "WORKTREE: $Repo"
        while ((Get-Content "$g\runner-release" -EA 0) -ne $me -and (Get-Id $Hold) -eq $Hold) { Start-Sleep 1 }; if ((Get-Id $Hold) -ne $Hold) { Say "#${Issue}: SESSION ENDED" }
    } finally { if ($Repo) { Close-Claim $lock } else { Unlock-Work $lock } }
    exit 0
}
if (-not $Release) {
    $s = Get-Session; if (-not $s) { throw 'NO CLAUDE SESSION ABOVE THIS COMMAND' }; $log = "$logDir\claim-$key-$(Get-Date -Format 'yyyyMMdd-HHmmss').log"
    $h = Start-Process cmd.exe "/d /c `"powershell -NoProfile -ExecutionPolicy Bypass -File `"$PSCommandPath`" -Issue $Issue -Hold `"$s`" -Log `"$log`" > `"$log`" 2>&1`"" -WindowStyle Hidden -PassThru; $null = $h.Handle; exit (Wait-Claim $h $log 100)   # 100 s: under the 120 s of a tool call
}
if ($lock = Lock-Work $key) { if (Test-Path $dir) { $Repo = $dir; Push-Location $Repo; $Repo = (Get-Location).Path; Close-Claim $lock } else { Unlock-Work $lock; Say "#$Issue RELEASED" }; exit 0 }   # no live holder: recover what a dead one left
$g = Get-GitDir $dir; $rec = @((Get-Content "$g\runner-claim" -EA 0) -split ' ', 3)
if ($rec.Count -lt 3 -or (Get-Id $rec[0]) -ne $rec[0]) { Say "#$Issue IS RUNNING IN ANOTHER SESSION, NOT RELEASED"; exit 1 }
if ($rec[1] -ne (Get-Session)) { Say "#$Issue IS HELD BY ANOTHER CLAUDE SESSION, NOT RELEASED"; exit 1 }
Set-Content "$g\runner-release" $rec[0]; $h = Get-Process -Id ($rec[0] -replace '@.*'); $null = $h.Handle; $ok = $h.WaitForExit(100000); $on = $false
Get-Content $rec[2] | ForEach-Object { if ($on) { $_ }; if ($_ -like 'WORKTREE: *') { $on = $true } }; exit [int](-not $ok)
