You work unattended. Every issue of the milestone "{{MILESTONE}}" is closed. Check that the result holds together. You are on the latest commit of the default branch. Change no file.

Goal: either a list of defects to fix, or a report the owner can sign off.

Do: run the full test suite, lint and build, and exercise the milestone's main outcomes the way a user would.

Done when one of these is true:
- Defects found: each one is a new issue in the milestone "{{MILESTONE}}" with steps to reproduce, acceptance criteria and a size label. Nothing else.
- No defects: one new issue titled `Milestone report: {{MILESTONE}}` exists in the milestone, with the labels `milestone-report` and `needs-human`. It says what was delivered (issue numbers), what you ran and the results, what is parked or unverified, and that the owner closes the milestone.

{{RULES}}
