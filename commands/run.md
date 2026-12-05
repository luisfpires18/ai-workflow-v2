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

While it runs, watch its output file with the Monitor tool (re-arm it when it expires) and pass each new `[day time]` line to the user as it appears, with no comment of your own.

When the script exits, stop the monitor and report from its output: issues merged, issues parked (with the reason line), milestones that got a report, and where the logs are. If it fails to start (no GitHub remote, uncommitted changes, missing `gh` or `claude`), show the error line and stop; do not work around it.
