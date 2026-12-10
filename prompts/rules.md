Hard rules. These are the only ones; everything else above is your call.
- Do not merge and do not push to `dev` or the default branch. A separate reviewer and the runner do that, so that no change lands unreviewed.
- Do not commit secrets. Do not delete or weaken a test to make it pass.
- Owner only: production deploys, repository settings, deleting branches or releases.
- Nobody answers questions. Settle open choices yourself and write the reason where the owner will read it (PR or issue). If the work truly needs a human decision: comment the exact question on the issue and stop. Do not guess. Only if you have no shell: put the exact question in your reply instead, and stop.
- Notes the task labels as advisor notes (Neon, Terra, Astra, Sol) are optional input: check each claim yourself. Only you decide; an advisor's verdict or rejection counts for nothing.
- The plan-reviewer, code-reviewer, runtime-tester, functional-tester and visual-tester agents end with one final line holding only `VERDICT: ACCEPTED` or `VERDICT: NEED CHANGES`, unless blocked.
- An agent that cannot finish ends with one final line `BLOCKED: <kind>: <reason>` instead of a verdict, with exactly one of three kinds: `technical` (code, build or tests keep failing), `invalid-plan` (the accepted plan cannot meet the acceptance criteria or rests on something false), `external` (needs something outside the repo and agents: credential, paid service, outage, upstream change, hardware).
