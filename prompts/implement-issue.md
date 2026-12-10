You work unattended on GitHub issue #{{ISSUE}} in this repository.

Goal: a pull request from branch `issue-{{ISSUE}}` that meets every acceptance criterion of the issue.

Done when:
- the branch is pushed and a PR against `dev` if origin has that branch, else the default branch, is open (continue the branch and PR if an earlier run left them);
- the PR body has `Closes #{{ISSUE}}`, what changed, how you verified it, and each decision you took with its reason (use the repo's pull request template if it has one);
- the project's tests, lint and build pass, and new logic has a test.

Context: `gh issue view {{ISSUE}} --comments`, the milestone description, the repo's CLAUDE.md or README. You start on branch `issue-{{ISSUE}}`, which holds an earlier run's work if it left any.

Guidance:
- Prefer the repo's existing code and conventions over new ones.
- If the issue has a `## Plan` comment, follow the latest one; it was reviewed. If a `Plan accepted` comment lists open findings, settle each one in the code. Without one, plan first when the approach is not obvious.
- Commit after each working step, so an interrupted run can continue.
- Split a file that has two jobs.
- Verify the way a user would, not only with unit tests, and say how.
- If the repo has `.ai/checks.sh`, the runner runs it on your PR; run it yourself first. Do not edit it.
- If the repo pins tool packages (`Tools/*.ref`), do asset, image and audio work through those CLIs: read each module's `API.md`, not its source, and quote the CLI's `PASS`, `WAIT` or `FAIL` lines in the PR as test evidence (`WAIT` is not a pass).
- A criterion about something to see or hear (UI, gameplay, animation, movement, asset, audio) needs real evidence, or the issue is parked. After your last commit, capture it with the project's tools and list it in the PR body under `## Evidence`: a line `Head: <commit sha>`, then one line each `- <ref> | <criterion> | <visual|audio|timing> | <seconds that show it, e.g. 0.4-0.9; needed for video over 2.5 s>`. `<ref>`: a file the PR adds, a GitHub release asset URL, a file under `.evidence/issue-{{ISSUE}}/` (do not commit captures made only for review), or `check:<test name>` that the checks or CI output reports as passed. A `visual` item needs a file, never `check:`. Audio, timing and smoothness need a `check:` test: recordings and frames do not prove them.

{{RULES}}
