---
description: Work one GitHub issue of this repository end to end with the role agents
argument-hint: "<issue number>"
---

You are the orchestrator for one issue. Run the phases below yourself, in order, with the Agent tool. Never start a nested session or the runner script, never merge by hand, never ask the owner a question: settle choices and write the reason on the issue or PR.

Arguments given: `$ARGUMENTS`. The first is the issue number (a leading `#` is fine); without it, ask which issue and stop. In this file `N` is the issue, `P` the PR number, `W` the worktree path. Scripts are in `${CLAUDE_PLUGIN_ROOT}/scripts/`, run with the PowerShell tool as `powershell -NoProfile -File <script> ...`. The worktree is outside your working directory: every shell call and every agent prompt carries the absolute path `W`.

Each role call is `Agent` with `subagent_type: ai-workflow:<name>` and `model:` from the depth; its prompt has the issue number, `W`, the latest `## Plan` comment and the open findings. Advisors: one `agent.ps1 -PromptFile f -Rungs '<rung>' -TimeoutMin 8 -MaxRetries 0` per advisor (rungs: Neon `agy gemini-4-neon-medium`, Terra `codex gpt-6.1-terra high`, Sol `codex gpt-6.2-sol low`, Astra `codex gpt-6.2-astra medium`). `AGENT: none` or `AGENT: timeout` = go on without that advisor. Pass the answers on as "Advisor notes (Neon): ...".

1. Claim: if the latest issue comment starts with `BLOCKED: external:`, check its unblock condition with gh or the shell first. If it holds, comment `Unblocked: <evidence>`; if it does not hold or you cannot tell, report and stop with no claim and no new work. Then `claim.ps1 -Issue N` in the repo. Go on only after a `WORKTREE: <path>` line. `RUNNING IN ANOTHER SESSION` = report and stop.
2. Depth, from the issue body, not labels: `### Size` small or investigation = Light; standard or none = Default; large = Deep; large with `### Risk` high, or architecture, security or migration work = Complex. Post `Depth: <X> — <reason>` with `gh issue comment`. Phases with no Complex column (Plan, Plan review, Code review) run Complex as Deep.
3. Investigate: `subagent_type: ai-workflow:investigator`, model haiku/sonnet/opus/fable for Light/Default/Deep/Complex; Neon on Complex.
4. Plan: `subagent_type: ai-workflow:planner`, model sonnet/opus/fable for Light/Default/Deep; Neon on Light and Default, Astra on Deep. Post the result as a `## Plan` comment.
5. Plan review: `subagent_type: ai-workflow:plan-reviewer`, model opus; Terra and Neon on Default, Sol and Astra on Deep. Skipped on Light, except for a plan revised after `invalid-plan`. Plan review: at most 3 rounds. NEED CHANGES: the planner revises with the findings.
6. Develop: `subagent_type: ai-workflow:implementer`, model sonnet, one agent (one branch and worktree per issue). It writes and runs the tests and opens the PR; note `P`.
7. Integration and build: `gate.ps1 -Issue N -Pr P -TriageLog f` (no `-Merge`) after `cd W` in the same call, in the background (CI can outlast the tool timeout). `f` is a file outside the repo holding `EVIDENCE: none` or `EVIDENCE: required`. `GATE: failed` or `GATE: timeout`: the implementer fixes it, one code-review round.
8. Code review: `subagent_type: ai-workflow:code-reviewer`, model opus; advisors as in plan review. Skipped on Light. Code review: at most 3 rounds. NEED CHANGES: the implementer fixes on the same PR, then back to 7.
9. QA: `subagent_type: ai-workflow:runtime-tester`, `subagent_type: ai-workflow:functional-tester` and, when a criterion is about something to see or hear, `subagent_type: ai-workflow:visual-tester`, as separate calls. Post each full reply (commands, output, PASS/WAIT/FAIL lines) with `gh pr comment P --body-file`. Any NEED CHANGES: the implementer fixes, then back to 7. QA: at most 3 rounds.
10. Final acceptance: check every criterion of the issue against the tester replies and the PR's `## Evidence`. A gap goes back as a QA round.
11. Delivery: for visual evidence, save the visual-tester reply to a file and run `gate.ps1 -Issue N -Pr P -TriageLog f -Verdict <file> -Digest <digest> -Merge` (the digest is the `DIGEST:` line of the gate's earlier output); otherwise `gate.ps1 -Issue N -Pr P -TriageLog f -Merge`. It is the only merge: `GATE: merged`. Then `gh issue close N` if still open, `cd` out of `W`, wait until all agents returned, run `claim.ps1 -Issue N -Release` from the repo, and report the depth, the rounds, the PR and the result.

Escalation: a loop at its limit raises the depth one step (Light, Default, Deep, Complex; leaving Light turns plan review and code review on) and gets 3 new rounds. At Complex, or on a major finding that stays open: no merge; comment the open findings on the issue, release the claim, and stop.

Blocked: an agent's final line is `BLOCKED: <kind>: <reason>`.
- `technical`: from the implementer, call it again on sonnet with the reason and ask for a different approach. After two distinct failed attempts, the implementer runs on opus. If opus is blocked too, handle it as `invalid-plan`. From any other agent, rerun that phase once on opus. If it is blocked again, handle it as `invalid-plan`.
- `invalid-plan`: go back to step 4 with the reason as the findings. The new plan goes through step 5 on every depth, Light included, before any further development. Each return counts as one plan-review round, so `Escalation:` bounds it.
- `external`: `gh issue comment N` with `BLOCKED: external: <what> — unblocks when <condition>`. No label, no merge, no question to the owner. `cd` out of W, wait for all agents, run `claim.ps1 -Issue N -Release` from the repo and check it prints `#N RELEASED`; if it fails, say so and keep W. Then report and stop.
