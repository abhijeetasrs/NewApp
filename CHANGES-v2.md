# Changes in v2 (2026-12-10)

| # | File | Change | Why |
|---|------|--------|-----|
| 1 | `scripts/ai-workflow/ScopeRules.psm1` | `Get-ConfigList` returns `,@(...)` | An empty list (e.g. `planApprovers: []`) came back as `$null`; `.Count` threw under StrictMode and the hook blocked every code edit. 13 of 29 tests failed. |
| 2 | `scripts/ai-workflow/check-pr.ps1` | PR body line endings converted to LF | Bodies edited in the GitHub web form use CRLF; every section check failed. |
| 3 | `.claude/settings.json`, `.claude/commands/create-pr.md` | `pwsh` -> `powershell` | PowerShell 7 is not installed on Windows by default; the hook failed closed and blocked every edit. |
| 4 | `README.md` | Setup steps 4-6 rewritten (PowerShell, Pester 5, workspace trust); test notes updated | Windows ships Pester 3.4; Claude Code ignores the `allow` list until the workspace is trusted. |
| 5 | `scripts/ai-workflow/ScopeRules.psm1` | Claude may not write a plan with `Approved by:` / `Approved on:` filled in | Otherwise a person could "approve" by flipping Status only, under a name Claude pre-filled. |
| 6 | `.claude/settings.json`, `CLAUDE.md` | `dotnet format` moved from allow to ask; format only changed files | It rewrote files across the whole solution without asking, outside the approved plan. |
| 7 | `docs/changes/_TEMPLATE.md` | New sections: Database objects, Feature switch, Deployment and rollback | Matches how SQL / stored-procedure changes are actually shipped. |
| - | `scripts/ai-workflow/ScopeRules.Tests.ps1` | 5 new tests (29 -> 34) | Cover fixes 1 and 5. |
| 8 | `.claude/commands/implement.md` | STOP with no code edits if the plan commit fails or is declined; skip the plan commit if it already exists; continue if Jira is down (plan commit is the record); never rewrite history | In a test run `/implement` wrote code although the plan commit had been declined. |
| 10 | `.claude/commands/start-ticket.md` | Change Type must come from the Jira field; if missing, STOP. Developer may pass `product` / `project:<Customer>` as an override, which is recorded as a Jira comment; never overrides a value Jira has. Arguments read from `$ARGUMENTS`. | With the field missing it took the classification from the ticket description. |
| 11 | `.claude/commands/release-notes.md` | Arguments read from `$ARGUMENTS` (version, tag, branch); reports a fix version that does not exist in Jira | `$1/$2/$3` arrived shifted by one position. |
| 9 | `.claude/agents/scope-reviewer.md`, `.claude/commands/review-scope.md`, `.claude/commands/create-pr.md` | Verdict based on the final diff (reverted commits do not block); fixes only as new commits, never `git rebase` / `reset --hard` / force-push; use the plan's acceptance criteria if Jira is down | `/create-pr` refused a branch whose final diff was clean because of a reverted commit, and suggested `git rebase`, which `settings.json` denies. |
| 12 | `.mcp.json` | Atlassian MCP endpoint `v1` -> `v2` (`https://mcp.atlassian.com/v2/mcp`) | Atlassian deprecated v1; it stops working on 2027-03-01, after which no command can reach Jira. |
| 13 | `README.md` | Setup step 1: choose `global-json-file` or `dotnet-version` in the CI build job | The CI build job failed on the first PR of a repository without `global.json`. |

Tested on Windows 11, PowerShell 5.1, Pester 5.7.1: 34/34 Pester tests; 26 direct hook cases; 10 check-pr
scenarios; commit-msg hook; 14 guard cases in headless Claude Code; full command flow in headless Claude Code on a
small .NET solution (/start-ticket with Jira down, /plan-change, /implement incl. declined and resumed plan commit,
/gen-tests, /review-scope with planted scope creep, /create-pr on a bad, a reverted and a clean branch).
GitHub (2026-12-11, private test repository): full happy flow on TEMP-113 with a real pull request. CI "AI workflow
checks" on GitHub Actions (pwsh 7): rule tests 34/34, check-pr blocked a PR with the empty template (5 errors) and
passed the correct one, build and tests green; PR reviewed and merged by a person; /release-notes on the merged main.
Not tested: the Jira fields Change Type, Customer, Release Note and fix versions (the test project TEMP does not have
them, and creating them needs a Jira admin). Branch protection was not enabled in the test repository, so the merge
button was active even while checks failed; README step 10 is required in real repositories.

Full flow with real Jira (armstrongltd.atlassian.net, project TEMP): TEMP-110 (product) and TEMP-111 (project, Acme)
went through all seven commands; plan, release-note and PR comments were written to the tickets as designed.

Open design gap found: a PROJECT ticket cannot add its customer test project to the solution file (root file owned by
the product), so customer tests do not run in CI. Options: let CI run every `tests/**/*.csproj`, or one solution
filter (`.slnf`) per customer kept in the customer folder, or a product ticket that registers each new test project.

Notes from testing:
- Changes to `.claude/` reach a ticket branch only after `main` is merged into it (or the branch is recreated).
- In headless runs, commands were blocked until `Skill` was allowed; check this in an interactive session and, if it
  happens there too, add `Skill(start-ticket)` etc. to `.claude/settings.json`.

Deferred to pilot feedback: path normalisation in the guard, PowerShell-tool permission rules, running CI checks
from the base branch, PR-title key check (only if squash merging), plan traceability by full path, docs-only commits
before the plan, SQL file pairing in check-pr, database safety hook, /rca command, trivial-change path, safety sign-off.
