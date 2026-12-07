---
description: Run the autonomous issue loop on this repository (all open milestones, or one)
argument-hint: "[milestone number or title] [max issues]"
---

Start the ai-workflow runner on the repository in the current working directory. You are only the launcher: the script does the work in fresh processes. Do not implement, review or merge any issue yourself, in this session or in subagents.

Arguments given: `$ARGUMENTS`
- First, if present: the milestone (number or title). Absent: all open milestones.
- Second, if present and a number: the most issues to work this run.

Run this in the background with the PowerShell tool (it can take hours), adding `-Milestone` and `-MaxIssues` only when given:

```
powershell -NoProfile -ExecutionPolicy Bypass -File "${CLAUDE_PLUGIN_ROOT}/scripts/run.ps1" -Repo "<current working directory>" -Milestone "<milestone>" -MaxIssues <n>
```

Before starting, tell the user in one line what will run and on which repository. Agents started by the script run with `bypassPermissions` in that repository.

While it runs, watch its output file with the Monitor tool. Re-arm the monitor when it expires without saying so, and write nothing when there are no new lines. Show progress as your task list, not as copied lines:
- `=== Issue #N title ===`: add an item `#N title`, in progress.
- `Size:` and `Step:` lines: rewrite that item as `#N title · <size> · <step> (<tool and model>)`.
- Merged, parked, waiting for the owner or split: complete the item and write one line, `#N title · <size> · <outcome>`, adding for a parked issue the verdict or error line before it.
- Any other line that reports trouble (timeout, retry, worktree kept): pass it on unchanged.

When the script exits, stop the monitor and report from its output: one table (issue, size, result, reason if parked), then milestones that got a report, and where the logs are. If it fails to start (no GitHub remote, uncommitted changes, missing `gh` or `claude`), show the error line and stop; do not work around it.
