---
description: Audit this repository read-only and file a cleanup plan as an issue
---

Audit the repository in the current directory and file the cleanup plan as an issue. Never write in the repository, commit, claim or merge, and never ask the owner a question. It takes no argument.

Run every command with the PowerShell tool. No variable survives between calls, so write printed paths out: `R` is the output of `git rev-parse --show-toplevel`, `T` of step 1, `A` is `T\src`.

Before every `Agent` call, print one line: `<agent> picked up <what> with model <model>`, e.g. `investigator picked up #12 with model haiku`.

1. Temp folder, outside the repository: `$T = Join-Path $env:TEMP "ai-check-$([guid]::NewGuid().ToString('N'))"; New-Item -ItemType Directory $T | Out-Null; $T`
2. Snapshot every file but git's own: `Get-ChildItem -LiteralPath 'R' -Recurse -Force -File | Where-Object { $_.FullName -notmatch '\\\.git(\\|$)' } | Get-FileHash | ForEach-Object { "$($_.Hash) $($_.Path)" } | Sort-Object | Set-Content -Encoding UTF8 'T\before.txt'`
3. Copy the working tree (tracked files with their edits and untracked files; no ignored files, no `.git`): `[Console]::OutputEncoding = [Text.Encoding]::UTF8; (git -C 'R' ls-files -co --exclude-standard -z) -split [char]0 | Where-Object { $_ -and (Test-Path -LiteralPath "R\$_" -PathType Leaf) } | ForEach-Object { $d = Join-Path 'A' $_; $null = New-Item -ItemType Directory -Force (Split-Path $d); Copy-Item -LiteralPath "R\$_" -Destination $d }`
4. Audit only `A`. In one message:
   - Run the `code-audit` skill with the Skill tool, argument `A`, and skip its Step 4. If the Skill tool does not list it: print `check failed: the code-audit skill is not available`, remove `T` and stop.
   - `Agent` with `subagent_type: ai-workflow:investigator`, model sonnet: findings with `file:line` on complexity, unused files, instructions (CLAUDE.md, prompts, agent text), token waste, folder structure, file separation (a file doing several jobs, or a folder mixing concerns), SOLID and OOP violations (a class or module with several reasons to change, depending on concrete details, or needless inheritance), and duplication. Small focused files are the goal, but never suggest splitting a file only to meet a line count (CLAUDE.md forbids it).

   Every agent prompt names `A` as the project root, and every command an agent runs, runs in `A`, never in `R`.
5. Before anything is filed, write the snapshot of step 2 to `T\after.txt`, then `Compare-Object (Get-Content 'T\before.txt') (Get-Content 'T\after.txt')`. If it prints anything: show it, print `check failed: the audit changed <paths>`, file nothing, remove `T` and stop.
6. Merge the findings, remove duplicates, drop what the repository's CLAUDE.md rules out, and turn `A\` paths into repository-relative ones. Write `T\body.md`:
   - first line `Audited: <branch>@<sha>; local changes: <paths from git status --porcelain, or none>`;
   - `## Cleanup plan`: numbered steps `N. <change> — <file:line> — <why>`, one commit each, deletions first, then restructuring; a step on a locally changed or untracked path ends `(local change)`;
   - `## Acceptance criteria`: `- [ ] The tests pass after every kept step.`

   Then `gh issue create --title "Cleanup plan: <repository folder> <yyyy-MM-dd>" --body-file 'T\body.md'` (the date from `Get-Date -Format yyyy-MM-dd`), then `gh issue comment <url> --body 'BLOCKED: external: a cleanup plan runs only through /ai-workflow:cleanup — unblocks when this issue is closed'` (so `/ai-workflow:run` and `/ai-workflow:issue` leave it to cleanup), then `Remove-Item -Recurse -Force 'T'` (only `T`). With no finding left, the plan is `No step: nothing to clean up.`; file it the same way, then `gh issue close <url> --comment 'Nothing to clean up.'`.
7. Final message: `<n> files, unchanged` (the lines of the snapshot) and the issue URL.
