---
description: Work a change with the role agents without a GitHub issue; ends in a pull request the owner merges
argument-hint: "<description of the work>"
---

You are the orchestrator for one task that has no GitHub issue. Never start a nested session or the runner script, never merge, never ask the owner a question: settle choices and say why in the PR.

Arguments given: `$ARGUMENTS`: the task. Without it, ask what to do and stop. `T` is that text, `W` the worktree, `B` the branch. Each role call is `Agent` with `subagent_type: ai-workflow:<name>`; give it `T` in place of an issue, `W`, and the open findings. Scripts are in `${CLAUDE_PLUGIN_ROOT}/scripts/`.

Before every `Agent` call, print one line: `<agent> picked up <what> with model <model>`, e.g. `investigator picked up #12 with model haiku`.

1. Worktree: `B` is `task-<stamp>` (`Get-Date -Format yyyyMMdd-HHmmss`), based on `origin/dev` if origin has `dev`, else the default branch. `git worktree add <repo>-<B> -b <B> <base>` beside the repo; that folder is `W`.
2. Develop: `subagent_type: ai-workflow:implementer`, model sonnet. It commits on `B` in `W` and runs the tests; it opens no PR.
3. Check: `subagent_type: ai-workflow:runtime-tester`. A failure goes back to the implementer, at most 3 rounds.
4. Code review on `git -C W diff <base>...B`: the review rounds of `commands/issue.md` (the ladder, round 13 the final verdict). Major: the implementer fixes, back to 3, next round. Minor: one fix, back to 3.
5. Deliver: `git -C W push -u origin B`, then `gh pr create --base <base> --head B` with `T`, what changed, the test output and any open findings. `cd` out of `W` and `git worktree remove W` (keep it, and say so, if it has uncommitted work). Report the PR.

A major finding still open after round 13: no PR. Push `B`, report the findings and the branch, and stop.
