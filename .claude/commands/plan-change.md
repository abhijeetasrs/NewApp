---
description: Explore the code and write the change plan for the current ticket (for human approval)
argument-hint: "[extra instructions]"
---
Write the implementation plan for the ticket on the current branch. Extra instructions from the developer: $ARGUMENTS

1. Get the Jira key and change type from the branch name (`git branch --show-current`). If the branch is not a ticket
   branch, STOP and ask the developer to run `/start-ticket`.
2. Read the ticket again with the Atlassian MCP tools, including comments and linked issues. If the acceptance criteria
   are missing or vague, list the questions that must be answered and ask whether to continue with stated assumptions.
3. **Explore before proposing.** Find the code involved, how it is called, existing tests, and — for product changes —
   usages under the project folders. You may query the database read-only to understand the schema. Do not edit code.
   For database objects: read the **current live definition** on the shared dev database (it may differ from older
   scripts in `database/`), find every caller (`sys.sql_modules` text search, jobs, API / C# code, Edge), and the
   existing tests in `tests/db/` that cover the object. Fill the template's "Database objects" table and list the
   change and rollback scripts and the database test in "Files to change".
4. Find the smallest change that meets the acceptance criteria while following `CLAUDE.md` and the folder rules.
   If the ticket cannot be done within its classification (for example a project change that needs a product change),
   say so now and propose the split instead of a plan.
5. Write the plan to `docs/changes/<KEY>.md` with the **Write** tool, following `docs/changes/_TEMPLATE.md` exactly.
   Keep `Status: Draft` and leave `Approved by:` and `Approved on:` empty. In "Files to change" list **every** file by
   its full repository path, including tests and docs — CI warns about any changed file the plan does not mention.
   Fill in "Out of scope" and "Impact and risks" honestly; say "none" rather than leaving a line out.
6. Show the developer a short summary of the plan and any open questions, then end with:
   > Please review `docs/changes/<KEY>.md`. If you agree, set `Status: Approved`, `Approved by: <name>` and today's
   > date yourself (the approver must be in `planApprovers` if your team uses that list), then run `/implement`.
   > To change the plan, tell me what to change.

Never mark the plan as approved yourself. Do not start implementing in this command.
If the plan has to change later, rewrite it in full; it goes back to Draft and needs approving again.
