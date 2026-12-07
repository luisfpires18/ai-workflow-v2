# ai-workflow-v2

You write GitHub milestones and issues. A script loop implements, reviews, merges and closes them.

There is no master session. `scripts/run.ps1` starts a fresh, lean agent process for every step (about 8k tokens at start: no user CLAUDE.md, plugins, hooks, skills or MCP servers), so context never builds up and nothing asks for permission.

## Flow

```
run.ps1, per issue (order: milestone due date, then the milestone's "## Tasks" list or issue number; dependencies respected):
  lint            no acceptance criteria: parked before any work
  triage          only without a size label: haiku picks size and risk
  investigation   findings as an issue comment, follow-up issues, close. No PR.
  small           implement -> checks -> CI -> merge
  standard        investigate (agy or codex) -> plan (fable) -> plan review -> implement -> checks -> CI -> review -> fix -> merge
  large           split into child issues ("Part of #N"); the parent becomes an epic and closes with its children
then, per milestone with no open issue left:
  close-out       full test suite; defects become new issues (max 3 rounds), else a report issue for the owner
```

- **Checks** are the project's `.ai/checks.sh`, run by the runner on the PR branch. A PR that edits that file fails. No such file: skipped.
- **Investigation** (standard only): `agy`, else `codex`, reads the repository and writes a brief of at most 80 lines for the planner. Neither installed: the planner investigates by itself.
- **Plan** (standard only): a fresh Fable session posts a `## Plan` comment on the issue; a reviewer checks it. An issue with a "Plan accepted" comment skips the phase.
- **Review** is a separate read-only session: first available of `codex`, `agy`, `claude`.
- **Verdict** of a plan or PR review: accepted, or need changes. Major: the findings become a sub-issue that is worked at once (the plan is revised, the PR is fixed), then a new review, 3 times at most. Minor, or still open after that: the findings are posted and the work goes on; on a PR one fix session applies the minor ones first. Review findings never park an issue.
- **Checks or CI** still failing after the fix rounds, a timeout, or no result: the issue is parked with `needs-human` and a comment. The loop goes on; only issues that depend on it wait.
- **High risk** (`risk:high`): CI and review run, then the owner merges.
- **Usage limit or API error**: waits and retries the same step. **Crash**: start `run.ps1` again; it continues from the branch and PR.
- **Small change without an issue**: ask Claude in a normal session. The runner is for issues.

## Hard rules

Enforced by the script, not by prose:
- An issue without acceptance criteria is parked, not worked.
- A standard issue is implemented only after its plan is accepted by a reviewer.
- Only the runner merges, and only after the project checks, CI and (standard) an accepted review.
- The runner never closes a milestone and never merges a `risk:high` PR.
- The runner never works in your folder. It creates a git worktree beside it, at `<repo>-runner`, works there, and removes it when the run ends. Your branch and your uncommitted changes are not touched.
- Leftover work of an interrupted session is committed to its issue branch before the worktree is removed, never deleted.

Every agent also gets [prompts/rules.md](prompts/rules.md). Everything else is guidance the agent weighs: reuse existing code, plan when the approach is not obvious, verify like a user. The only exact-format lines are the ones the script parses: `RESULT:`, `VERDICT:`, `SIZE:`, `RISK:`, `Closes #N`, `Part of #N`, `Depends on #N`.

## Writing issues

Title says what. Body says why and lists acceptance criteria. Shared context goes in the milestone description or the target repo's `CLAUDE.md` (keep it short; agents read it on demand).

Templates for a target repo are in `templates/`: an issue form, a PR template and a milestone description. Copy `templates\github\*` into the repo's `.github\` folder.

Optional labels: `size:investigation|small|standard|large`, `risk:high`, `model:<id>`, `blocked`. The issue form's Size, Type and Risk fields count the same. Triage runs only when the issue gives no size.

Order and dependencies: `Depends on #N` in an issue body, or a `## Tasks` list in the milestone description with lines like `1. #12 Title (depends on: #10)`.

**Project tools.** A target repo with its own `.claude/settings.json` (and `.mcp.json`) gets exactly those plugins and MCP servers in work sessions, and nothing from the user level. Triage and review sessions always start bare. A repo without it runs bare throughout.

## Run

Needs `gh` (logged in), `git`, `claude`. Optional reviewers: `codex`, `agy`. The target repo needs a GitHub remote. Its folder may be on any branch, with uncommitted changes.

```powershell
.\scripts\run.ps1 -Repo F:\path\to\target-repo -Milestone "v1.0"
```

From a Claude Code session in the target repo, with the plugin installed: `/ai-workflow:run 5` (milestone number or title, optional second argument for the most issues), or `/ai-workflow:issue 324` for one issue (optional second argument forces the size). The session only launches the script and passes on its progress lines (`SONNET IS IMPLEMENTING...`, `CODEX REVIEW DONE: ACCEPTED`).

One issue from the shell: `.\scripts\run.ps1 -Repo <path> -Issue 324 [-Size small]`. `-Size` overrides the issue's size for that run; risk always comes from the issue.

Sizes, models and fix rounds: the `$tiers` table at the top of `scripts/run.ps1`. Logs: `%LOCALAPPDATA%\ai-workflow\logs\<repo>\`, one file per step. Self-check (offline): `.\tests\run-tests.ps1`.

## Plugin and hooks

The repo is also the Claude Code plugin `ai-workflow` and its own marketplace. It adds the `/ai-workflow:run` and `/ai-workflow:issue` commands and three hooks, which exist only where the plugin is enabled:

| Hook | Event | What it does |
|---|---|---|
| `hooks/file_size.py` | PreToolUse `Write\|Edit` | Hard stop at 600 lines for files people read. Data and scene files are exempt. |
| `rtk hook claude` | PreToolUse `Bash` | RTK output filter. Does nothing where `rtk` is missing. |
| `hooks/project_plugins.py` | SessionStart `startup` | Installs the plugins the project's `.claude/settings.json` enables and this PC lacks, adding marketplaces from `extraKnownMarketplaces`. Run `/reload-plugins` after a first install. |

```powershell
claude plugin marketplace add <owner>/<repo>
claude plugin install ai-workflow@ai-workflow
```

After installing, remove the `rtk hook claude` entry from `~/.claude/settings.json`, or it runs twice. To update: raise `version` in `.claude-plugin/plugin.json`, push, then `claude plugin marketplace update ai-workflow` and `claude plugin update ai-workflow@ai-workflow` on each machine. Project-only rules go in that project's `.claude/settings.json`. Runner sessions do not load plugin hooks.

## Security

Agents run with `--permission-mode bypassPermissions`. Anyone who can write an issue on the repo can steer them: keep the repo private or restrict who can open issues. Reviewers run read-only.
