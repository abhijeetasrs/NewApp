# AI-Assisted Engineering Workflow — Claude Code starter kit (.NET + SQL)

> **v3 (15 Dec 2026):** adds the SQL / stored-procedure workflow: rules and instructions, the database guard hook and
> the rollback check in `check-pr.ps1`. Tested end to end with a real database change. See `CHANGES-v3.md`.

A starter kit that makes AI-assisted changes to the shared product **scoped, consistent and traceable**:

```
Jira ticket (Product | Project)
   │  /start-ticket WMS-123      → checks classification, creates branch product/WMS-123-… or project/<customer>/WMS-123-…
   ▼
/plan-change                     → Claude explores and writes docs/changes/WMS-123.md  (Status: Draft)
   │  developer reviews and sets Status: Approved + Approved by   ← only a person can do this
   ▼
/implement                       → commits the approved plan first, posts it to Jira, codes within the plan, commits "WMS-123 …"
   │  /gen-tests                 → test-writer subagent: new tests + regression set
   ▼
/review-scope                    → scope-reviewer subagent flags unnecessary / out-of-scope changes
   ▼
/create-pr                       → PR description (Jira ref, scope, tests, impact) checked by check-pr.ps1; release note to Jira
   ▼
CI: rule tests + check-pr.ps1 + build/test + CODEOWNERS approvals
   ▼
/release-notes 2026.12           → release + technical notes from Jira release notes and approved plans
```

## What enforces what

| Rule | Guidance (Claude) | Enforced locally | Enforced in CI |
|------|-------------------|------------------|----------------|
| Change is classified Product/Project | `/start-ticket` | branch name convention (scope guard) | `check-pr.ps1` |
| Jira key on branch, commits, PR | commands | `.githooks/commit-msg` | `check-pr.ps1` |
| Plan approved before coding | `/plan-change`, `/implement` | scope guard blocks edits until the plan is approved, and blocks Claude approving it | `check-pr.ps1`: approved plan exists **and** was committed before any code |
| Coding standards | `CLAUDE.md` | — | build, review (add `dotnet format --verify-no-changes` once the code base passes it) |
| Product vs project separation | folder `CLAUDE.md` files | scope guard | `check-pr.ps1`, CODEOWNERS |
| No unnecessary changes | `/review-scope` | — | warning for files not in the plan; human review |
| PR has Jira ref, scope, tests, approvals | `/create-pr`, PR template | — | `check-pr.ps1`, branch protection |
| Workflow rules not changed by AI | `CLAUDE.md` | scope guard (protected paths) | CODEOWNERS |
| Claude changes only `*_Tests` databases; no passwords in commands or files | `CLAUDE.md` | database guard (`db-guard.ps1`) | — (people deploy) |
| Every SQL script has a rollback script and is in the plan | `/implement`, `/review-scope` | — | `check-pr.ps1` |
| The rules themselves work | — | — | Pester tests (`ScopeRules.Tests.ps1`) |

The scope guard checks Claude's file-editing tools only. It cannot stop files being written through shell commands or
edited by hand, so **CI and branch protection are the real gate**; the guard gives fast feedback and keeps Claude on
track. (Arbitrary shell commands are not pre-approved in `settings.json`, so the developer is asked before Claude runs one.)

## Path rules

| Path class (in `workflow.config.json`) | Default | Product ticket | Project ticket |
|---|---|---|---|
| `productPaths` | `src/Product/`, `tests/Product/` | ✔ | ✘ |
| `projectRoots` (one folder per customer) | `src/Projects/`, `tests/Projects/` | ✘ | ✔ own customer only |
| any other repo file (solution, `Directory.Build.props`, packages, pipelines) | — | ✔ | ✘ |
| `sharedPaths` | `docs/` | ✔ | ✔ |
| `planFolder` | `docs/changes/` | own plan, never approve it | own plan, never approve it |
| `unrestrictedPaths` | `docs/release-notes/`, `.pr-body.md` | ✔ (no ticket needed) | ✔ |
| `protectedPaths` + every `CLAUDE.md` | `.claude/`, `.githooks/`, `.github/`, `scripts/ai-workflow/`, `.mcp.json` | people only | people only |

All code and test edits also require the ticket's plan to be approved.

## Contents

| Path | Purpose |
|------|---------|
| `CLAUDE.md` | Team rules: workflow, C# standards, DB safety, domain cautions. **Fill in the placeholders.** |
| `src/Product/CLAUDE.md`, `src/Projects/CLAUDE.md` | Extra rules Claude loads when working in those folders |
| `.claude/settings.json` | Shared permissions (allow/ask/deny) and the scope-guard hook |
| `.claude/commands/*.md` | `/start-ticket`, `/plan-change`, `/implement`, `/gen-tests`, `/review-scope`, `/create-pr`, `/release-notes` |
| `.claude/agents/*.md` | `scope-reviewer` and `test-writer` subagents |
| `.mcp.json` | Atlassian (Jira/Confluence) MCP server, shared with the team |
| `scripts/ai-workflow/workflow.config.json` | Folder layout, Jira key pattern, optional plan approvers — **adjust to your repo** |
| `scripts/ai-workflow/ScopeRules.psm1` | Shared rules used by the hook and CI |
| `scripts/ai-workflow/ScopeRules.Tests.ps1` | Pester tests for the rules |
| `scripts/ai-workflow/scope-guard.ps1` | Claude Code PreToolUse hook |
| `scripts/ai-workflow/db-guard.ps1` | Claude Code PreToolUse hook for database safety (shell commands and file edits) |
| `scripts/ai-workflow/check-pr.ps1` | CI / pre-PR check |
| `docs/changes/_TEMPLATE.md` | Plan template (one plan per ticket, kept in the repo) |
| `.github/pull_request_template.md`, `.github/CODEOWNERS`, `.github/workflows/ai-workflow-check.yml` | PR template, required approvers, CI |
| `.githooks/commit-msg` | Rejects commits without the Jira key |
| `.gitignore.append` | Lines to add to your `.gitignore` |

## Setup (pilot repository)

1. **Copy the kit** into the repository root. Merge `.gitignore.append` into `.gitignore`.
   CI build job: keep `global-json-file: global.json` in `.github/workflows/ai-workflow-check.yml` only if the repository
   has a `global.json`; otherwise switch to `dotnet-version` with the repository's .NET version(s), e.g. `8.0.x`.
2. **Match your layout** in `scripts/ai-workflow/workflow.config.json` (`productPaths`, `projectRoots`, `sharedPaths`,
   `mainBranch`, `maintenanceBranchPattern`, `jiraKeyPattern`) and the matching lines in `CLAUDE.md`.
   If product and projects live in **separate repositories**, the repository is the boundary: put everything in
   `productPaths` and leave `projectRoots` empty in the product repo, and do the reverse in each project repo.
3. **Fill in `CLAUDE.md`** (stack, build commands, standards). Keep it short; link to longer docs instead of pasting them.
4. **PowerShell**: the hook and `/create-pr` call Windows PowerShell 5.1 (`powershell`), which every Windows PC has.
   Claude Code on Windows runs hook commands through Git Bash, so Git for Windows must be installed (Claude Code needs
   it anyway). The hook command ends in `|| exit 2`: if PowerShell is missing or the script errors, Claude's edits are
   **blocked** with the error rather than silently allowed. On Linux/macOS developer machines, change `powershell` to
   `pwsh` (PowerShell 7) in `.claude/settings.json` and `.claude/commands/create-pr.md`. CI uses `pwsh`.
5. **Test the rules**: Pester 5 is needed; Windows ships with Pester 3.4, which cannot run these tests.
   `Install-Module Pester -MinimumVersion 5.0 -Scope CurrentUser -SkipPublisherCheck` once, then
   `Invoke-Pester ./scripts/ai-workflow/ScopeRules.Tests.ps1 -Output Detailed`.
6. **Trust the workspace**: each developer starts `claude` interactively in the repository once and accepts the trust
   dialog. Until then Claude Code **ignores the `allow` list** in `.claude/settings.json` (every command prompts).
   Then a smoke test: on `main`, ask Claude to add a comment to any `.cs` file — it must be blocked with
   "not a ticket branch". If it says `powershell: command not found` or similar, fix step 4 first.
7. **Git hook**, once per clone: `git config core.hooksPath .githooks` (on Linux/macOS also `chmod +x .githooks/commit-msg`).
8. **Jira**: add three fields — **Change Type** (single select: Product, Project), **Customer** (single select, values
   matching the customer folder names) and **Release Note** (text). Make Change Type required before "In Progress" with a
   workflow validator. Create a **fix version** per release (e.g. `2026.12`) and set it on each ticket. Creating fields
   needs a Jira site admin; creating versions needs *Administer Projects* in that project. Connect Jira to your Git host
   (GitHub for Jira / Azure DevOps / Bitbucket integration) so branches, commits and PRs containing the key show on the
   ticket automatically.
   *Without these fields the kit still works:* `/start-ticket` stops and asks the developer to pass the classification
   (`/start-ticket WMS-123 project:Acme`), which it records as a Jira comment; the release note goes into a Jira comment;
   `/release-notes` builds the notes from merged commits and flags the missing fix version.
9. **Atlassian MCP**: check the current server URL in Atlassian's "Rovo MCP server" docs and update `.mcp.json` if it
   differs. Each developer runs `/mcp` in Claude Code once to sign in with their own Atlassian account.
10. **Branch protection** on `main` and `release/*`: require PRs, the `AI workflow checks` and build checks, at least one
   approval and **Code Owner review**; replace the team names in `.github/CODEOWNERS`.
11. **Database access**: give Claude Code's SQL connection a **read-only login** on a dev/test database. If you share
    that MCP server through `.mcp.json`, read the connection string from an environment variable, never commit it.
12. **Database test suite** (only if the repository has SQL changes): put the suite in `tests/db/` (`run_suite.ps1`,
    `_common/`, `_template.sql`, `suite_list.txt`, `README.md`) and the SQL scripts in `database/`. Create a test
    database whose name ends in `_Tests` (the suite refreshes it from the dev database) and a SQL login that may restore
    and write only there. Developers pass the password at run time (`$env:SQLCMDPASSWORD`), never in a file.
    If your folders differ, change `dbFolder`, `dbTestsFolder` and `productPaths` in `workflow.config.json`.

### Azure DevOps instead of GitHub
Move the PR template to `.azuredevops/pull_request_template.md`, use branch policies instead of CODEOWNERS
(required reviewers by path), and add pipeline steps:

```yaml
- checkout: self
  fetchDepth: 0
- pwsh: |
    Install-Module Pester -MinimumVersion 5.0 -Force -Scope CurrentUser
    Invoke-Pester ./scripts/ai-workflow/ScopeRules.Tests.ps1 -CI
  displayName: Test workflow rules
- pwsh: |
    $branch = "$(System.PullRequest.SourceBranch)" -replace '^refs/heads/', ''
    $target = "$(System.PullRequest.TargetBranch)" -replace '^refs/heads/', ''
    ./scripts/ai-workflow/check-pr.ps1 -BaseRef "origin/$target" -BranchName $branch
  displayName: AI workflow checks
```
Azure DevOps does not pass the PR description to pipelines by default. To check it, fetch it with the REST API and add
`-PrBody ... -RequirePrBody`; otherwise rely on the required-reviewer policy.

### Optional: automatic AI review on every PR
On GitHub, the official Claude Code GitHub Action (`anthropics/claude-code-action`) can run the same scope review on
each PR. Point its prompt at `.claude/agents/scope-reviewer.md`. It needs an API key or cloud-provider credentials as a
repository secret; check that your licence covers it.

## Database (SQL) changes

Most warehouse logic lives in stored procedures, so a SQL change follows the same flow as C# code, with these rules:

| Step | What happens for a database object |
|------|-----------------------------------|
| `/plan-change` | Claude reads the **live** object text, its callers and its tests on the dev database (read-only) and fills the plan's "Database objects" table |
| `/implement` | Claude saves the live text as `database/<KEY>_<object>_rollback.sql` and writes `database/<KEY>_<object>.sql` = the same text plus marked changed lines (`-- <KEY> <date>: <why>`); re-runnable; never deployed by Claude |
| `/gen-tests` | The test-writer adds a rolled-back test in `tests/db/<area>/` and runs `tests/db/run_suite.ps1 -WithFile <script>` (fresh copy of the dev database, change applied, whole suite) |
| `/review-scope` | Every change file has a rollback file; only marked lines differ from it; no objects outside the plan; no passwords |
| `/create-pr` | PR section "Database deployment" lists the scripts in order with their rollbacks; suite result under Tests |
| After merge | **A person** backs up the database, runs the scripts, checks live text == script, runs `run_suite.ps1 -Tier smoke`, notes it in Jira |

Rules for the team:
- No direct changes on shared databases through SSMS: every change is a ticket and a script, or git and the database
  drift apart. A nightly suite run (and a live-vs-repository compare) catches changes made outside the process.
- Site settings (rules, request types, slotting) are changed with `_SiteValues.sql` scripts in the repository.
- Claude runs scripts and tests only on `*_Tests` databases.

What the database guard (`db-guard.ps1`) does, for every Bash / PowerShell command and file edit by Claude:
- `sqlcmd` / `Invoke-Sqlcmd` that only reads (SELECT, `OBJECT_DEFINITION`, `sp_helptext`) may run on any database;
- anything that writes or runs a script file (`-i`, `-InputFile`, INSERT/UPDATE/DELETE/CREATE/ALTER/DROP/EXEC/BACKUP/
  RESTORE ...) is allowed only when every database it names matches `dbTestDatabasePattern`; a write that names no
  database is blocked;
- passwords on the command line (`-P`, `Password=`) and passwords written into files are blocked
  (`$env:SQLCMDPASSWORD` set by the developer is fine);
- it checks the command text only: it cannot see inside a script that another script runs (e.g. `run_suite.ps1`,
  which refuses any test database not ending in `_Tests` itself). It adds about 0.6 s to each command.

## Daily use for a developer

```
claude
> /start-ticket WMS-482
> /plan-change      (then review the plan, set Status: Approved + your name)
> /implement
> /gen-tests
> /review-scope
> /create-pr
```

## Special cases

- **Ticket needs both product and project changes:** split it into two linked tickets. The PRODUCT ticket adds the
  generic extension point or setting and merges first; the PROJECT ticket uses it. `/start-ticket` and `/plan-change`
  stop and propose this split.
- **Ticket reclassified after work started:** the branch name is now wrong. Create a new branch with the right name from
  the same commit and continue there; CI will reject the old one.
- **Fix for an older release (maintenance branch):** `/start-ticket WMS-123 release/2026.10` creates the branch from that
  release branch; the PR targets the same branch and CI uses it as the base. Forward-port with a separate ticket or a
  cherry-pick PR that keeps the key.
- **Plan needs to change during implementation:** Claude rewrites the plan, which puts it back to Draft and blocks
  further edits until it is approved again. This is intended: the approved plan always matches the work.
- **Urgent production fix:** same flow with a short plan. Don't add a bypass; a two-line plan takes a minute to approve.
- **Change Type not set in Jira:** `/start-ticket` stops; it never takes the classification from the description,
  labels or comments. Set the field, or pass it yourself: `/start-ticket WMS-123 product` or
  `/start-ticket WMS-123 project:Acme`. The override is posted to Jira as a comment and can never contradict a value
  Jira already has.
- **Plan commit declined or failed:** `/implement` stops without editing any code. Commit the plan yourself
  (`git add docs/changes/WMS-123.md && git commit -m "WMS-123 Add approved plan"`) and run `/implement` again.
- **Jira unavailable:** `/implement` continues (the committed plan is the record); `/review-scope` uses the plan's
  acceptance criteria. Post the plan and release note to Jira when it is back.
- **A commit was wrong and later reverted:** the verdict is based on the final diff, so a reverted change does not
  block the PR. Fix things only with new commits or `git revert`; never `rebase`, `reset --hard` or force-push.
- **New customer test project:** a project ticket cannot add it to the root solution file (product-owned), so its tests
  do not run in CI until a product ticket registers it, or CI runs every `tests/**/*.csproj` (open decision).

## Strength of the plan approval

By default, approval is a line in the plan file that only a person can write, committed before any code and checked in
CI. Choose how strict you need it:

1. **Default:** the developer approves their own plan. Fast; the record is in git and in Jira.
2. **Named approvers:** list names in `planApprovers` (for example the team lead and senior developers). The hook and
   CI only accept those names. Use this at least for product changes.
3. **Approval in Jira:** for a verified identity, have the approver set a "Plan approved by" user field (or transition
   the ticket to "Plan approved") in Jira, and change `/implement` to check that field. Jira records who did it.

Whichever you choose, the PR reviewer should check that the plan and the diff match. `/review-scope` and the CI warnings
for files not mentioned in the plan make that quick.

## Rollout suggestion

1. **Week 1–2:** team lead + 2 senior developers use the kit on 5–10 real tickets in one repo. Tune `CLAUDE.md`,
   the plan template and the reviewer's strictness. Note every time the guard blocked something wrongly.
2. **Week 3:** turn on the CI checks as *warnings* (`continue-on-error: true`), then as *required*.
3. **Week 4+:** roll out to the rest of the team with a 1-hour walkthrough; copy the kit to the other repositories.
4. **Keep improving:** when a review finds the same problem twice, add a rule to `CLAUDE.md` or the reviewer through a
   PR. Review the rules monthly and remove ones that no longer help — a long `CLAUDE.md` is followed less well.
5. **Measure:** cycle time per ticket, PR review rounds, out-of-scope findings per PR, escaped defects, and the share of
   AI-assisted commits (from the `Co-Authored-By` trailer).

## Notes and limits
- Written against Claude Code features as of mid-2026 (custom commands, subagents, hooks, `.mcp.json`).
  If a field name has changed, check the Claude Code docs: *Settings*, *Hooks*, *Slash commands*, *Subagents*, *MCP*.
- v2 was tested on Windows 11 with Windows PowerShell 5.1 and Pester 5.7: the Pester tests, the scope guard called
  directly, `check-pr.ps1` in a test repository (including CRLF PR descriptions), the commit-msg hook, and the guard
  inside headless Claude Code, and the full command flow (`/start-ticket` to `/release-notes`) against a real Jira
  project for one product and one customer ticket, and once more with a real GitHub pull request: GitHub Actions on
  `pwsh` 7 ran the rule tests, blocked a PR with an empty description and passed the correct one. Not tested yet: the
  Jira fields of step 8 (the test project did not have them). Run steps 5 and 6 on your own machines before the pilot.
- In headless runs (`claude -p`) the commands only ran once `Skill` was allowed. If the same happens interactively, add
  `Skill(start-ticket)` etc. to the `allow` list in `.claude/settings.json`.
- Changes to `.claude/` reach a ticket branch only after `main` is merged into it, or the branch is recreated.
- `dotnet format` asks before running: it can rewrite files across the whole solution, outside the approved plan.
  Prefer `dotnet format --include <changed files>`.
- MCP tool names for Jira depend on the Atlassian server version, so the commands describe the action
  ("read the ticket with the Atlassian MCP tools") instead of hard-coding tool names.
- `Read(...)` deny rules in `settings.json` stop Claude's Read tool, not shell commands; keep real secrets out of the
  repository (user secrets, a key vault or environment variables).
