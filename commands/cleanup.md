---
description: Carry out a cleanup plan issue, testing every step and reverting what breaks the tests
argument-hint: "[plan issue number]"
---

Carry out the cleanup plan that `/ai-workflow:check` filed. Never merge by hand and never ask the owner a question.

Arguments given: `$ARGUMENTS`. The plan issue `N` (a leading `#` is fine); without it, the newest open issue whose title starts with `Cleanup plan:`; none: say so and stop. `P` is the PR number, `W` the worktree path, `<default>` the default branch (`gh repo view --json defaultBranchRef -q .defaultBranchRef.name`). Run commands with the PowerShell tool; no variable survives between calls, so write values out. Every command and agent prompt carries the absolute path `W`.

1. If `gh pr list --head issue-N --state merged --json number` lists a PR: `gh issue close N`, report and stop. Else `claim.ps1 -Issue N` (in `${CLAUDE_PLUGIN_ROOT}/scripts/`, run in the repository); go on only after a `WORKTREE: W` line. `RUNNING IN ANOTHER SESSION` = report and stop. Every stop from here on ends with `cd` out of `W`, no agent left running, and `claim.ps1 -Issue N -Release`.
2. Baseline, the last tested commit: only this command pushes `issue-N`, and only tested commits, so local leftovers are dropped and their step runs again. `git -C W fetch -q origin; if ($LASTEXITCODE) { throw 'fetch failed' }; git -C W ls-remote --exit-code --heads origin issue-N | Out-Null; $b = switch ($LASTEXITCODE) { 0 { 'origin/issue-N' } 2 { 'origin/<default>' } default { throw 'ls-remote failed' } }; git -C W reset -q --hard $b; git -C W clean -fdq; "BASELINE: $b"`
   Done steps: those with a `cleanup step <k>:` comment on `N`, and those with a `cleanup #N step <k>:` commit in `origin/<default>..HEAD` (post the missing comment as `kept <sha>`). `P` = the open PR of `issue-N`, if any.
3. The test command `X`: `.ai/checks.sh` (with Git's bash, not WSL's) if it exists; else the command the repository's CLAUDE.md or README says to run before commit. None: comment that on `N` and stop.
4. Before: run `X` in `W`. If it fails, comment `Cleanup not started: tests fail before any change` with the failing lines on `N` and stop. Else `$t` = `git -C W rev-parse HEAD`; unless `N` already has one, comment `cleanup before: <X> passed at <t>`.
5. Loop, once per step of the plan that is not done, in order. `$s` = `$t`.
   - `Agent` with `subagent_type: ai-workflow:implementer`, model sonnet, the step, `W` and: `Scoped task, overriding your Done-when: in W, first check that this finding still holds there; if not, change nothing and end with STALE: <why>. Else make only this change and leave it uncommitted. No commit, no push, no PR, no tests.`
   - `git -C W reset --soft $s; git -C W add -A`. If the agent ended with `STALE:` or `git -C W diff --cached --quiet $s` exits 0: revert (below) and record `skipped: <why>`.
   - It fails if `git -C W diff --cached --quiet $s -- .ai/checks.sh` exits 1 (only the owner changes the checks), else run `X`. It passes only if `X` exits 0 and left nothing behind: `git -C W diff --quiet` exits 0 and `git -C W status --porcelain` has no `??`.
   - Pass: `git -C W commit -m "cleanup #N step <k>: <change>"`, then `git -C W push -u origin issue-N`. A push that fails: comment its error on `N` and stop, with nothing recorded. Else `$t` = the new HEAD and record `kept <sha>`.
   - Fail: revert with `git -C W reset --hard $s; git -C W clean -fd` (no `-x`: ignored files stay), record `reverted: <first failing line>`, then run `X` again. If it fails now (an ignored input was changed), comment `Cleanup stopped: tests fail after reverting step <k>` with the failing lines on `N`: no further step, no merge, stop.
   - A record is `gh issue comment N` with `cleanup step <k>: <record>`.
6. After: `git -C W rev-parse HEAD` must be `$t` with an empty `status --porcelain`; run `X` once more. That is the after result; if it fails, take the cleanup back off the branch: `git -C W diff --quiet origin/<default>...HEAD; if ($LASTEXITCODE) { $m = git -C W merge-base origin/<default> HEAD; git -C W restore -q --source=$m --staged --worktree .; git -C W commit -qm 'cleanup #N revert all'; git -C W push -q -u origin issue-N }`, `gh pr close P` when `P` exists, comment `Cleanup stopped: tests fail after the last step, all steps reverted` with the failing lines on `N` and stop. If `git -C W diff --quiet origin/<default>...HEAD` exits 0, nothing was kept: comment the records on `N` and stop. Else write a body file outside the repository: `Closes #N`, every `cleanup step` record on `N` (from all runs), the `cleanup before:` line and the after result. Then `gh pr create --head issue-N --title "Cleanup plan #N" --body-file f`, or `gh pr edit P --body-file f` when `P` exists. Note `P`.
7. Follow `${CLAUDE_PLUGIN_ROOT}/commands/issue.md` from step 7 to step 11 at Default depth, with these substitutions:
   - Each "the implementer fixes" is one run of the loop of step 5 with the findings as the change, committed as `cleanup #N fix: <change>` and recorded as `cleanup fix: <record>`. A reverted fix leaves its finding open and uses up the round.
   - `gh pr view P --json headRefOid -q .headRefOid`, run just before `gate.ps1 -Merge`, must be `$t`; else no merge: comment that on `N` and stop.
   - After `GATE: merged`, the gate's `HEAD:` line must be `$t`; if not, comment both SHAs on `N` and `P`. Then `gh issue close N` if still open, and `claim.ps1 -Issue N -Release`.

Final message: the records, the before and after results, `P` and whether it merged.
