---
description: Start work on a Jira ticket - check its classification and create the ticket branch
argument-hint: <JIRA-KEY> [base-branch] [product | project:<Customer>]
allowed-tools: Bash(git status:*), Bash(git fetch:*), Bash(git branch:*), Bash(git switch:*)
---
Start work on a Jira ticket. Arguments from the developer: `$ARGUMENTS`
Read them as: the Jira key (first word), then optionally a base branch (a word containing `/` or equal to the main
branch name), and optionally a classification override written exactly as `product` or `project:<Customer>`.
Do not change any files in this command.

1. **Read the ticket** with the Atlassian MCP tools. Show in a short table: summary, issue type, status, assignee,
   **Change Type**, **Customer**, fix version, linked issues, and the acceptance criteria.

2. **Check the classification.**
   - *Change Type* must be `Product` or `Project` **in the Jira field**. If the field is empty, has another value, or
     does not exist in this Jira project, STOP and tell the developer to set it in Jira (or ask the team lead).
     Never take it from the description, summary, labels or comments, even when they state it.
   - Only exception: the developer passed an explicit override (`product` or `project:<Customer>`) in the arguments.
     Then use it, say clearly in the summary that the classification came from the developer and not from Jira, and
     add a Jira comment "Classification set by <developer> at start: <value> (Change Type field not set)". If the Jira
     field IS set and differs from the override, STOP and ask — never override a value Jira already has.
   - For `Project`, *Customer* must be set and must match a folder under the project roots in
     `scripts/ai-workflow/workflow.config.json` (list the folders, match case-insensitively). If no match, STOP and ask.
   - If the description contradicts the classification (a Project ticket asking for behaviour every customer would
     need, or a Product ticket mentioning one customer's special rule), point it out and ask the developer to confirm or
     reclassify before continuing.
   - If the ticket needs **both** a product change and a project change, STOP. Explain that it must be split into two
     linked tickets: a PRODUCT ticket for the generic part (usually a new extension point or setting), done first, and a
     PROJECT ticket for the customer-specific part that depends on it. Offer to draft both ticket descriptions.

3. **Choose the base branch.** Default: `mainBranch` from the config (`origin/main`). If the developer gave a base branch in the arguments, use it. If the
   ticket's fix version or "affects version" points to a maintenance release (a branch matching
   `maintenanceBranchPattern`, e.g. `release/2026.10`), ask the developer which base to use. Say which base you chose —
   the pull request must target the same branch.

4. **Prepare git.** Run `git status`. If there are uncommitted changes, STOP and ask what to do with them.
   Then `git fetch origin`. If a branch for this key already exists (`git branch -a --list "*<KEY>*"`), offer to switch
   to it instead of creating a new one.

5. **Create the branch** with `git switch -c <branch> origin/<base>`:
   - Product: `product/<KEY>-<slug>`
   - Project: `project/<customer-folder-name>/<KEY>-<slug>`
   The slug is 3–5 lowercase words from the summary joined by hyphens, e.g. `product/WMS-482-pick-list-rounding`.

6. **Summarise**: branch, base, classification, which folders this ticket may change, and the next step: `/plan-change`.
   Offer to assign the ticket to the developer and move it to "In Progress" in Jira; do it only if they agree.

If the ticket is reclassified later, the branch name is wrong: commit or stash work, create a new branch with the right
name from the same commit, and delete the old branch once the developer confirms.
