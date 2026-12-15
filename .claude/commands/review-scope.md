---
description: AI review of the current branch - finds unnecessary or out-of-scope changes against the ticket and plan
---
Review the changes on the current branch before a pull request.

1. Get the Jira key from the branch name and read the ticket with the Atlassian MCP tools (summary, change type,
   customer, acceptance criteria).
2. Hand the review to the **scope-reviewer** subagent. Give it: the key, change type, customer, the acceptance
   criteria, the base ref (`origin/<base branch the ticket started from>`, usually `origin/main`), and the path of the plan `docs/changes/<KEY>.md`.
   If Jira is unavailable, say so and use the acceptance criteria from the approved plan instead.
3. Show the subagent's report to the developer unchanged, then list the concrete fixes you suggest.
   Do not change any files unless the developer asks you to fix specific findings.
   Suggest fixes only as new commits (edit back, or `git revert <sha>`); never suggest `git rebase`, `git reset --hard`
   or force-push — they are denied in `.claude/settings.json`.
