# One worktree and one lock per issue (<repo>-issue-<N>) and per milestone close-out. Dot-sourced by run.ps1 and claim.ps1 (uses $source, $default, $logDir, $Repo, Leave-Branch from gates.ps1).
# Leftovers of an interrupted session are never deleted: on an issue branch they are committed to it, elsewhere stashed ($Stash).
function Save-Leftover([switch]$Stash) {
    if (-not (git status --porcelain)) { return }
    if ("$(git symbolic-ref -q --short HEAD)" -like 'issue-*') { git add -A; git commit -q -m 'runner: leftover of an interrupted session' | Out-Null }
    elseif ($Stash) { git stash push -u -m 'runner: leftover' | Out-Null }
    if ($LASTEXITCODE -or ($Stash -and (git status --porcelain))) { throw "LEFTOVER NOT SAVED IN $((Get-Location).Path): commit it by hand." }
}
function Sync-Default { Save-Leftover -Stash; git fetch origin --quiet; Leave-Branch }   # latest default branch, clean tree
# The lock is an open file in the git common dir: Windows frees it when its holder dies. The file holds the holder's PID; one left in it belongs to a dead session.
function Lock-Work([string]$key) {
    try { $l = [IO.File]::Open("$(git -C $source rev-parse --path-format=absolute --git-common-dir)\ai-workflow-$key.lock", 'OpenOrCreate', 'ReadWrite', 'Read') } catch { return $null }
    if ($l.Length) { $b = New-Object byte[] $l.Length; $null = $l.Read($b, 0, $b.Length); Say "$($key.ToUpper()): TOOK OVER THE LOCK OF DEAD SESSION $([Text.Encoding]::ASCII.GetString($b))"; $l.SetLength(0) }
    $b = [Text.Encoding]::ASCII.GetBytes("$PID"); $l.Write($b, 0, $b.Length); $l.Flush(); $l
}
function Unlock-Work($l) { if ($l) { $l.SetLength(0); $l.Dispose() } }
# A dead session's agent may still run in the folder: kill it, and the git lock it may have left.
function Stop-Orphan([string]$name = 'runner-agent.pid') {
    $git = git -C $Repo rev-parse --absolute-git-dir; $f = Join-Path $git $name
    if (-not (Test-Path $f)) { return }
    $p = Get-Process -Id ([int]"$(Get-Content $f)") -ErrorAction SilentlyContinue
    if ($p -and $p.StartTime -le (Get-Item $f).LastWriteTime) {   # a later start time is another program that got the PID
        Say "KILLED THE AGENT OF A DEAD SESSION $($p.Id)"; taskkill /T /F /PID $p.Id | Out-Null; $p.WaitForExit()
        Remove-Item (Join-Path $git 'index.lock') -ErrorAction SilentlyContinue
    }
    Remove-Item $f
}
# Works in <source>-<key>, made if missing and reused with its leftovers otherwise. An issue key continues its branch.
# Returns '' or the reason to park. After Push-Location it never throws.
function Enter-Worktree([ValidatePattern('^[\w.-]+$')][string]$key) {
    $script:Repo = "$source-$key"; git -C $source worktree prune
    if (-not (Test-Path $Repo)) {
        $err = & { $ErrorActionPreference = 'Continue'; git -C $source worktree add -q --detach $Repo "origin/$default" 2>&1 }
        if ($LASTEXITCODE -ne 0) { return "Cannot create the worktree at ${Repo}: $err" }
    }
    Stop-Orphan; Push-Location $Repo; $script:Repo = (Get-Location).Path
    try { Sync-Default } catch { return "$_ The folder is kept." }
    if ($key -like 'issue-*') {
        $co = if (git rev-parse -q --verify "refs/heads/$key") { "git checkout -q $key && (git merge -q --ff-only origin/$key || git merge -q --ff-only origin/$default)" }
              elseif (git rev-parse -q --verify "refs/remotes/origin/$key") { "git checkout -q -b $key --track origin/$key" } else { "git checkout -q -b $key" }
        cmd /c "($co) 2>nul"
        if ("$(git symbolic-ref -q --short HEAD)" -ne $key) { return "Branch ``$key`` cannot be checked out in $Repo; it may be checked out in another folder. Commit there, run ``git checkout --detach``, then remove ``needs-human``." }
    }
    ''
}
# Leaves the worktree and releases the lock. The folder is removed unless it still holds uncommitted work.
function Exit-Worktree($lock) {
    try {
        if ($Repo -and $Repo -ne $source -and (Get-Location).Path -eq $Repo) {   # not before Enter, never in the owner's folder
            try { Save-Leftover } catch { Say "$_" }
            $dirty = [bool](git status --porcelain); Save-Evidence $Repo $logDir; Pop-Location
            if ($dirty) { Say "WORKTREE KEPT, IT HOLDS UNCOMMITTED WORK: $Repo" }
            else { git -C $source worktree remove --force $Repo; if ($LASTEXITCODE -ne 0) { Say "COULD NOT REMOVE THE WORKTREE (A PROGRAM MAY HOLD FILES OPEN): $Repo" } }
            $script:Repo = ''
        }
    } finally { Unlock-Work $lock; try { $rp = "$env:LOCALAPPDATA\ai-analysis\record.py"; if (Test-Path $rp) { Start-Process python "`"$rp`" ingest" -WindowStyle Hidden -WorkingDirectory (Split-Path $rp) } } catch {} }   # metrics of the sessions that never pass Invoke-Agent
}
