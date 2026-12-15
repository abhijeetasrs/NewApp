---
description: Implement the approved plan for the current ticket
---
Implement the approved plan for the ticket on the current branch.

1. Read `docs/changes/<KEY>.md` (key from the branch name). It must contain `Status: Approved` and a name after
   `Approved by:`. If not, STOP and ask the developer to approve it first.
2. **Record the approval before any code.**
   - Commit the plan file on its own: `<KEY> Add approved change plan`. CI checks that this commit comes before any
     code commit on the branch. Skip this if the branch already has a commit containing the approved plan.
   - **If this commit fails or is declined, STOP. Do not edit any code, test or config file.** Show the developer the
     exact commands to make the commit themselves and ask them to run `/implement` again afterwards.
   - Post the plan to the Jira ticket as a comment with the Atlassian MCP tools, headed
     "Approved implementation plan (approved by <name>, <date>)". If Jira is unavailable, say so and continue: the
     plan commit is the record; the developer posts the comment later.
3. Implement the plan step by step. Follow `CLAUDE.md` and the folder rules.
   - Change only the files listed in the plan. If another file genuinely needs to change, STOP, explain why, and ask
     whether to update the plan (it then needs re-approval) or raise a separate ticket.
   - If the scope guard blocks an edit, do not look for a way around it (no shell commands to write files) —
     explain the block to the developer.
   - **Database objects** (the plan's "Database objects" table), one object at a time:
     a. Export the object's current definition from the shared dev database **read-only**
        (e.g. `SELECT OBJECT_DEFINITION(OBJECT_ID('dbo.<name>'))`). Save it unchanged as
        `database/<KEY>_<name>_rollback.sql` (for a new object, the rollback drops it).
     b. Write `database/<KEY>_<name>.sql` = that same text with the change, using `CREATE OR ALTER`. Mark every changed
        line `-- <KEY> <dd-MM-yyyy>: <why>`. Do not reformat or reorder untouched lines.
     c. Tables, columns, indexes, rule rows: guarded with `IF NOT EXISTS` so the script can run twice. Site values go in
        `database/<KEY>_<topic>_SiteValues.sql` with an undo line.
     d. Never run a script against a shared database. Running it on a `*_Tests` database is allowed.
4. Add or update tests as the plan's test plan says (use the `test-writer` subagent for larger test work).
5. Run `dotnet build` and the relevant `dotnet test` projects. Fix failures your change caused; report others.
   For database changes run `tests/db/run_suite.ps1 -WithFile database/<KEY>_<name>.sql` (several files: run the
   suite once per file in deployment order, or with a combined file listed in the plan). Report the summary line and
   every failing check; explain whether each failure is caused by the change, an out-of-date test, or a data issue.
6. Update the documentation the plan lists.
7. Commit in small logical steps. Every message starts with the key: `<KEY> Short imperative summary`.
   Keep the `Co-Authored-By: Claude` trailer that Claude Code adds — it shows which commits were AI-assisted.
   If a commit fails or is declined, stop and report; do not carry on with further changes on top of uncommitted work.
   Never rewrite history (`git rebase`, `git reset --hard`, `git commit --amend` of pushed commits, force-push).
8. Finish with: what was done, test results, anything that deviated from the plan, and the next step: `/review-scope`.
   For database changes also list the scripts in deployment order. Do not deploy them: a person deploys after the PR
   is merged (backup, run the scripts, check live text == script, smoke tier).
