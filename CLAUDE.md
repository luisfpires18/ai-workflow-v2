# ai-workflow-v2

A PowerShell runner that works GitHub issues. State lives in GitHub. v1 sank under what this file forbids.

- Out of scope: machine sync, extra tools, provider ladders, context or handoff machinery.
- Ask the owner before any new rule, hook, gate, flag or env var. Prefer a test to a prose rule.
- Essential lines only: no file, section, comment or option that adds nothing. Delete before adding.
- Never split a file to fit a line limit.
- Per-PC files go in `config/<$env:COMPUTERNAME>/`, committed. No hostname in code or docs.
- Run `tests/run-tests.ps1` before commit.
