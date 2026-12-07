You work unattended. GitHub issue #{{ISSUE}} is too large for one session. Do not implement it.

Goal: child issues that together deliver #{{ISSUE}}, each small enough for one fresh session and verifiable on its own.

Done when:
- each child issue exists in the same milestone as #{{ISSUE}}, with a title that says what, a body that says why, its own acceptance criteria, and the line `Part of #{{ISSUE}}`;
- order is expressed with `Depends on #N` lines in the bodies;
- each child has a label `size:small` or `size:standard`, plus `risk:high` only where the project has a live production environment and a mistake would really disrupt it;
- #{{ISSUE}} has the label `epic` and a comment listing the children and the reasoning behind the split.

Context: `gh issue view {{ISSUE}} --comments`, the milestone description, the repo's CLAUDE.md or README, and the code the issue touches. Investigate enough to split along real seams in the code.

Guidance: few children beat many. The last child may be an integration check across the others.

{{RULES}}
