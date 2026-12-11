# ai-workflow-v2

You write GitHub milestones and issues. A script loop implements, reviews, merges and closes them.

No session does the work itself. `scripts/run.ps1` starts a fresh, lean agent process for every step (about 8k tokens at start: no user CLAUDE.md, plugins, hooks, skills or MCP servers), so context never builds up and nothing asks for permission.

## Flow

```
run.ps1, per issue (order: milestone due date, then the milestone's "## Tasks" list or issue number; dependencies respected):
  lint            no acceptance criteria: parked before any work
  triage          haiku picks the size when unknown, and whether the criteria need visual evidence
  investigation   findings as an issue comment, follow-up issues, close. No PR.
  small           implement -> checks -> CI -> visual review (if needed) -> merge
  standard        investigate (agy or codex) -> plan (fable) -> plan review -> implement -> checks -> CI -> review -> fix -> visual review (if needed) -> merge
  large           split into child issues ("Part of #N"); the parent gets a comment listing them and is closed
then, per milestone with no open issue left:
  close-out       full test suite; defects become new issues (max 3 rounds), else a report issue for the owner
```

- **Checks** are the project's `.ai/checks.sh`, run by the runner on the PR branch. A PR that edits that file fails. No such file: skipped.
- **Investigation** (standard only): `agy`, else `codex`, reads the repository and writes a brief of at most 80 lines for the planner. Neither installed: the planner investigates by itself.
- **Plan** (standard only): a fresh Fable session posts a `## Plan` comment on the issue; a reviewer checks it. An issue with a "Plan accepted" comment skips the phase.
- **Review** (plan and PR, runner and `/ai-workflow:issue`) climbs a ladder, one rung per round: Luna + Hydrogen, Terra + Neon, Sol + Neon, Astra + Carbon (codex + agy), each at low, medium, high effort. agy's Gemini out of usage passes to agy's Claude; neither answering, Claude reviews at the rung's level. Round 13 is the final verdict: Fable medium, Opus if Fable is out. The `$ladder` in `scripts/review.ps1`.
- **Verdict** of a plan or PR review: accepted, or need changes. It counts only from the answer of a reviewer that finished (codex: its `-o` file; agy: the `response` of its JSON result), never from the echoed prompt. Major: the findings become a sub-issue that is worked at once (the plan is revised, the PR is fixed), then a new review on the next rung. Minor: the findings are posted and the work goes on; on a PR one fix session applies them first. A plan still major after the final verdict goes on with its findings posted. A PR still major is fixed and judged again by the final verdict until it accepts: it never merges with a major finding.
- **Visual review**: see below.
- **Never parks on work**: failing checks or CI, a timeout, no verdict, a failed merge, missing evidence or a session with no result go back to a fixer or a new session (five on the tier's model, then opus until done). A question for a human is answered by the next session itself. Only an issue without acceptance criteria, or a worktree it cannot commit, parks.
- **Usage limit or API error**: waits and retries the same step. **Crash**: start `run.ps1` again; it continues from the branch and PR.
- **Work without an issue**: `/ai-workflow:issue "<description>"` files it first (its milestone, else `Unplanned`, which is never closed out); `/ai-workflow:task "<description>"` files nothing and ends in a PR you merge.

## Hard rules

Enforced by the script, not by prose:
- An issue without acceptance criteria is parked, not worked.
- A standard issue is implemented only after its plan is accepted by a reviewer.
- Only the runner merges, and only after the project checks, CI and (standard) an accepted review.
- An issue that needs visual evidence is merged only after its reviewers accept that evidence.
- Work lands on `dev` when origin has that branch (web apps), else on the default branch (games): issue branches start there, PRs target it, and the gate refuses a PR with another base.
- The runner never closes a milestone.
- `scripts/gate.ps1 -Issue N -Pr P [-TriageLog f] [-Verdict f -Digest d -Merge]` is the merge gate a Claude session calls, in the issue's own worktree (it checks out `issue-N` there): `.ai/checks.sh`, CI, fresh evidence, and with `-Merge` a merge by head SHA. It refuses on stale evidence. Last line `GATE: passed|merged|failed|timeout|evidence`.
- The runner never works in your folder. Each issue gets its own git worktree beside it, `<repo>-issue-<N>` (a milestone check, `<repo>-milestone-<N>`), on the branch `issue-<N>`, and is removed when the issue is done. Your branch and your uncommitted changes are not touched.
- One lock per issue lives in the repo's git folder, held as long as its session lives. A second session on the same issue, or on a milestone check, skips it (`RUNNING IN ANOTHER SESSION`, a result, not a failure; exit 0 with `-Issue`). The lock of a dead session is taken over by the next claim or release, which kills the agent it left running first.
- Leftover work of an interrupted session is committed to its issue branch, never deleted; a re-run continues from that branch and its PR. A folder that holds work that could not be committed is kept, and the issue parks.

Every agent also gets [prompts/rules.md](prompts/rules.md); the runner adds the `RESULT:` line and leaves out the `BLOCKED:` line, which only `/ai-workflow:issue` handles. Everything else is guidance the agent weighs: reuse existing code, plan when the approach is not obvious, verify like a user. The only exact-format lines are the ones the script parses: `RESULT:`, `VERDICT:`, `SIZE:`, `EVIDENCE:`, `SEEN`, `PROVES`, the PR's `## Evidence` lines, `Closes #N`, `Part of #N`, `Depends on #N`.

## Visual evidence

For criteria about something to see or hear (UI, gameplay, animation, movement, assets, audio). Required when triage does not answer `EVIDENCE: none` (no answer counts as required), or when the PR lists evidence. Nothing in the issue or PR switches it off.

The implementer lists it in the PR body under `## Evidence`; the manifest format is in [prompts/implement-issue.md](prompts/implement-issue.md) (the agent's own copy: [agents/implementer.md](agents/implementer.md)).

- The runner copies each file to the log folder with its sha256. Missing, empty or unreadable evidence goes to the fixer. Stale evidence (a commit after `Head` that touches anything else) or a bad manifest line goes to the fixer.
- Video becomes frames: 3 to 8 per window, one every 0.25 s or less often for long windows, at most 24 per clip, each named by its millisecond. A clip over 2.5 s needs windows.
- `audio` and `timing` (smoothness too) are never judged from frames. They need `check:<name>`: a line of this round's `.ai/checks.sh` or CI run log must report that test as passed (`ok`, `PASS`, a tick), and the reviewer must confirm the test asserts the property. Otherwise the issue parks.
- `codex` and `agy` (Gemini) each review alone and read-only. If neither is installed or has usage left, a read-only Claude Opus session reviews, marked as reduced independence. Nothing buys extra credits.
- Any rejection wins: sub-issue, fix, new evidence, new review; after 3 fixes opus at xhigh judges alone, until it accepts. A reviewer that cannot tell, skips an item, a file or a frame, or fails sends it to the final judge. Each round posts one PR comment with reviewers, models, observations and why one did not run.
- Fun, feel and art direction are the owner's to judge.

### What the reviewers can take in

`.\tests\visual-smoke.ps1 [-Tool codex,agy,claude]` probes the real CLIs with the fixtures in `tests/fixtures/` (spends usage). Result on Windows:

| Reviewer | How it gets files | Images and frames | Raw video | Raw audio |
|---|---|---|---|---|
| codex | `codex exec -C <repo> --sandbox read-only -i 1.png -i 2-t0ms.png -` | verified | no input mechanism | no input mechanism |
| agy, `gemini-4-carbon-high` | `agy --mode plan --output-format json --settings prompts/agy-review-settings.json --add-dir <dir>`, opens each file | **unverified** (usage limit); one screenshot read by hand | unverified (usage limit); failed by hand: it named words not in the clip | unverified (usage limit); failed by hand: right for 3 beeps, "six" for 5 |
| claude (last resort) | `claude -p --tools Read,Grep,Glob --add-dir <dir>` | verified | no input mechanism | no input mechanism |

So nothing is sent as video or audio. codex given a video with `-i` answers by running `ffmpeg` itself, which is not video input. A usage limit is detected at each review and never remembered; if a later probe shows new input support, the runner needs code for it.

## Writing issues

Title says what. Body says why and lists acceptance criteria. Shared context goes in the milestone description or the target repo's `CLAUDE.md` (keep it short; agents read it on demand).

Templates for a target repo are in `templates/`: an issue form, a PR template and a milestone description. Copy `templates\github\*` into the repo's `.github\` folder.

The issue form's Size and Type fields give the size; without them triage does. Labels are informational, except `no-dependencies`, which lets issues run in parallel.

Order and dependencies: `Depends on #N` in an issue body, or a `## Tasks` list in the milestone description with lines like `1. #12 Title (depends on: #10)`.

**Project tools.** A target repo with its own `.claude/settings.json` (and `.mcp.json`) gets exactly those plugins and MCP servers in work sessions, and nothing from the user level. Triage and review sessions always start bare. A repo without it runs bare throughout.

## Run

Needs `gh` (logged in), `git`, `claude`, and `ffmpeg` for visual evidence. Optional reviewers: `codex`, `agy`. The target repo needs a GitHub remote. Its folder may be on any branch, with uncommitted changes.

```powershell
.\scripts\run.ps1 -Repo F:\path\to\target-repo -Milestone "v1.0"
```

From a Claude Code session in the target repo, with the plugin installed: `/ai-workflow:run 5` (milestone number or title, optional second argument for the most issues; no argument: every open issue). `/ai-workflow:issue 324` works one issue itself: it claims it, picks a depth from the issue, runs the phases with the role agents and merges through `gate.ps1`.

`/ai-workflow:run` in Claude Desktop starts one run session, which starts a sub-session per issue; each posts its final report on the issue and archives itself; elsewhere each issue is a `claude -p` process. It ends with one line per issue:

- Issues labeled `no-dependencies` run up to 3 at once; any other issue runs alone.
- A small or standard issue with acceptance criteria gets `/ai-workflow:issue N` (as `claude -p`: this plugin and its hooks only, see Project tools). Any other issue gets `run.ps1 -Issue N`, which triages, investigates, splits or parks it.
- An issue waits until the issues it depends on are closed. A `BLOCKED: external:` issue is skipped and its condition checked again on every run; the others go on.
- A session that dies or hits a usage limit is started again after 15 minutes. Run `/ai-workflow:run` again after an interruption: it continues each branch. An issue with a merged `issue-N` PR is closed, never redone, so file a new issue instead of reopening one.
- Finished milestones get the close-out (`run.ps1 -MaxIssues 0`).

`/ai-workflow:check` audits the repository with your `code-audit` skill (it fails without it) and the investigator agent, on a copy, and files the cleanup plan as a `Cleanup plan:` issue, marked `BLOCKED: external:` so `/ai-workflow:run` skips it; it changes no file. `/ai-workflow:cleanup [N]` carries that plan out in the issue's worktree: it runs the tests before and after, tests every step, reverts one that breaks them, and merges the rest through `gate.ps1`.

One issue from the shell: `.\scripts\run.ps1 -Repo <path> -Issue 324 [-Size small]`. `-Size` overrides the issue's size for that run; risk always comes from the issue.

Sizes and models: the `$tiers` table at the top of `scripts/run.ps1`. Logs: `%LOCALAPPDATA%\ai-workflow\logs\<repo>\`, one file per step. Self-check (offline): `.\tests\run-tests.ps1`.

Metrics (issue, role, model, tokens, duration, result, retries) are recorded once the private `luisfpires18/ai-analysis` repo is cloned to `%LOCALAPPDATA%\ai-analysis`; `python query.py` there prints cost and failure rate per model. No AI call is made, and a recording that fails changes nothing in a step.

A Claude session holds one issue with `powershell -File scripts\claim.ps1 -Issue N`, run as a normal tool call from the repo or its worktree. It creates or resumes `<repo>-issue-<N>` on branch `issue-<N>`, prints `WORKTREE: <path>` and exits 0 while a background process keeps the lock. A second claim prints `RUNNING IN ANOTHER SESSION` and changes nothing. `-Release` commits leftovers to `issue-<N>`, removes the folder if clean (else says `WORKTREE KEPT`) and frees the lock. If the session dies, the holder does the same within seconds. Only the session that claimed can release a live claim. `cd` out of the worktree and let your agents return before you release. Needs a `claude.exe` session above the command (the native install).

A Claude session gets one read-only answer from other agents with `powershell -File scripts\agent.ps1 -PromptFile f -Rungs 'agy <model>;codex [model [effort]];chatgpt <profile> [model [effort]];claude <model> [effort]' [-Key VERDICT]`. The rungs, in that order, are tried in turn; a usage limit goes to the next, and when all are out it waits and goes again. `chatgpt` is `codex exec -p <profile>`: the profile is `$CODEX_HOME/<profile>.config.toml`, its own login. It prints the answer, then `AGENT: <rung>` (exit 0), `AGENT: timeout` (exit 2) or `AGENT: none` (exit 1). It picks no model and decides nothing; the answer is advice, not a `RESULT` line.

## Plugin and hooks

The repo is also the Claude Code plugin `ai-workflow` and its own marketplace. It adds the `/ai-workflow:run`, `issue`, `task`, `check` and `cleanup` commands and two hooks, which exist only where the plugin is enabled:

| Hook | Event | What it does |
|---|---|---|
| `rtk hook claude` | PreToolUse `Bash` | RTK output filter. Does nothing where `rtk` is missing. |
| `hooks/project_plugins.py` | SessionStart `startup` | Installs the plugins the project's `.claude/settings.json` enables and this PC lacks, adding marketplaces from `extraKnownMarketplaces`. Run `/reload-plugins` after a first install. |

```powershell
claude plugin marketplace add <owner>/<repo>
claude plugin install ai-workflow@ai-workflow
```

The plugin also holds eight role agents in `agents/` (`ai-workflow:investigator`, `planner`, `plan-reviewer`, `implementer`, `code-reviewer`, `runtime-tester`, `functional-tester`, `visual-tester`), built from the runner's prompts. Each `description` lists its models (the default is `model`; the caller passes another depth) and its advisors (Neon, Terra, Astra, Sol), which only give optional input.
The five reviewers and testers end with `VERDICT: ACCEPTED` or `VERDICT: NEED CHANGES`; the runner's own review prompts use `accept|minor|major` because `scripts/review.ps1` parses those. Every agent reads `prompts/rules.md`, the one rules file, and `/ai-workflow:issue` runs them; `run.ps1` still works as a script on its own, without the role agents.
`.\tests\agents-smoke.ps1` runs each agent and model on the real CLI (spends usage); `.\tests\run-tests.ps1` checks the files offline.

After installing, remove the `rtk hook claude` entry from `~/.claude/settings.json`, or it runs twice. To update: raise `version` in `.claude-plugin/plugin.json`, push, then `claude plugin marketplace update ai-workflow` and `claude plugin update ai-workflow@ai-workflow` on each machine. Project-only rules go in that project's `.claude/settings.json`. `run.ps1` sessions do not load plugin hooks.

## Security

Agents run with `--permission-mode bypassPermissions`. Anyone who can write an issue on the repo can steer them: keep the repo private or restrict who can open issues. codex and agy reviewers, and every evidence review, run read-only; Claude as the last code or plan reviewer is only told to be.
