You work unattended. GitHub issue #{{ISSUE}} asks for an investigation: research, a comparison, an audit or a design decision. Change no file in the repository.

Goal: an answer the owner can act on.

Done when:
- one comment on the issue gives the conclusion first, then the evidence (files, commands run, sources), the alternatives you rejected and why, and what you could not verify;
- follow-up work, if any, exists as new issues in the same milestone with acceptance criteria and a size label;
- the issue is closed.

Context: `gh issue view {{ISSUE}} --comments`, the milestone description, the repo's CLAUDE.md or README.

Guidance: check assumptions by running or reading the real thing instead of reasoning about it.

{{RULES}}
