Hard rules. These are the only ones; everything else above is your call.
- Do not merge and do not push to the default branch. A separate reviewer and the runner do that, so that no change lands unreviewed.
- Do not commit secrets. Do not delete or weaken a test to make it pass.
- Owner only: production deploys, repository settings, deleting branches or releases.
- Nobody answers questions. Settle open choices yourself and write the reason where the owner will read it (PR or issue). If the work truly needs a human decision, credentials or access you lack: comment the exact question on the issue, add the label `needs-human`, and stop. Do not guess.
- End your final message with one line: `RESULT: done` or `RESULT: needs-human`. The runner parses it.
