# Independent review of a PR, dot-sourced by run.ps1 (uses its $Repo, $root, $TimeoutMin, Say,
# Get-Prompt, Invoke-Claude). Reviewers are tried in order: codex, agy (Antigravity), claude.
# A reviewer that is not installed, fails or gives no verdict is skipped.
# Returns @{ verdict = 'accept' | 'reject' | ''; reviewer; log }.
function Get-Review([int]$issue, [int]$pr, [string]$issueText, [string]$logBase) {
    # shortcut: the whole diff goes into the prompt; a very large PR can overflow the reviewer and get parked.
    $prompt = Get-Prompt 'review' @{ ISSUE = $issue; PR = $pr; ISSUE_TEXT = $issueText; DIFF = (gh pr diff $pr) -join "`n" }
    $verdict = ''; $log = ''
    foreach ($reviewer in 'codex', 'agy', 'claude') {
        if (-not (Get-Command $reviewer -ErrorAction SilentlyContinue)) { continue }
        $log = "$logBase-$reviewer.log"
        switch ($reviewer) {
            'codex' { $null = Invoke-Agent 'codex exec --sandbox read-only -' $prompt $log ($TimeoutMin * 60) $Repo }
            'agy' {
                # agy ignores stdin, so it reads the prompt from a file that exists only during the review.
                # Not under .git: in a worktree that is a file, not a folder.
                $file = Join-Path $Repo '.runner-review.md'
                [IO.File]::WriteAllText($file, $prompt)
                $cmd = "agy --mode plan --settings `"$root\prompts\agy-review-settings.json`" -p `"Read the file .runner-review.md and follow its instructions exactly. Do not write a plan; just answer.`""
                $null = Invoke-Agent $cmd '' $log ($TimeoutMin * 60) $Repo
                Remove-Item $file -ErrorAction SilentlyContinue
            }
            'claude' { $null = Invoke-Claude $prompt $log 'opus' }
        }
        $verdict = Get-Result $log 'VERDICT'
        if ($verdict -in 'accept', 'reject') { break }
        $verdict = ''
        Say "Reviewer $reviewer gave no verdict; trying the next one."
    }
    @{ verdict = $verdict; reviewer = $reviewer; log = $log }
}
