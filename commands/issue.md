---
description: Run the autonomous workflow on one GitHub issue of this repository
argument-hint: "<issue number> [small|standard|large|investigation]"
---

Start the ai-workflow runner on one issue of the repository in the current working directory. You are only the launcher: the script does the work in fresh processes. Do not implement, review or merge the issue yourself, in this session or in subagents.

Arguments given: `$ARGUMENTS`
- First: the issue number (a leading `#` is fine). Without it, ask which issue and stop.
- Second, optional: a size to force. Without it the size comes from the issue itself (its `size:` label, then its `### Size` field), and only if the issue says nothing is it triaged.

Run this in the background with the PowerShell tool, adding `-Size` only when given:

```
powershell -NoProfile -ExecutionPolicy Bypass -File "${CLAUDE_PLUGIN_ROOT}/scripts/run.ps1" -Repo "<current working directory>" -Issue <number> -Size <size>
```

Before starting, tell the user in one line which issue will run, on which repository, and whether the size is forced. Agents started by the script run with `bypassPermissions` in that repository. Naming an issue also removes its `needs-human` label, since asking for it by number is the go-ahead.

While it runs, watch its output file with the Monitor tool, and re-arm the monitor when it expires. The script prints one line per event (`STARTING #650 OF M5 - title...`, `SONNET IS IMPLEMENTING...`, `CODEX REVIEW DONE: NEED CHANGES`). Pass each new line on as it is, with nothing added, and write nothing when there are no new lines.

When the script exits, stop the monitor and report from its output: the size used, and whether the issue was merged, is waiting for the owner (high risk), was split into child issues, or was parked (with the reason line), and where the logs are. If it fails to start, show the error line and stop; do not work around it.
