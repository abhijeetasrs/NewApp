# Blinkit WCS (kit v3 test repository) — instructions for Claude Code

<!-- Shared by the whole team. Changes go through a pull request approved by the team lead.
     Replace every <placeholder>. Keep this file short: Claude reads it at the start of every session. -->

## About this system
- Warehouse control system (WCS) for the Blinkit site: 4D pallet storage, DMS tote storage, HA area, GTP and PTL picking. Almost all logic is SQL Server stored procedures.
- Databases (SQL Server 10.10.12.236,1437, login ASRS; the developer sets the password in $env:SQLCMDPASSWORD before starting Claude — never write it anywhere):
  shared dev database AD_A1636_ASRS_Dev_V3 (READ-ONLY for you); test database AD_A1636_ASRS_Dev_V3_Tests.
  sqlcmd: `sqlcmd -S 10.10.12.236,1437 -U ASRS -C -I -d <db> ...`. Export an object: add `-y 0 -Q "SET NOCOUNT ON; SELECT OBJECT_DEFINITION(OBJECT_ID(<name>))"`.
- Database test suite: `powershell -NoProfile -File tests/db/run_suite.ps1 -Tier smoke -WithFile <script>` from the repo root. It takes 5-10 minutes: give the command a 600000 ms timeout. (Pilot: smoke tier instead of the full run.)
- Tech stack: .NET <version>, C#, ASP.NET Core, EF Core, SQL Server, <message bus>, <UI framework>.
- Solution: `<Solution>.sln`. Build: `dotnet build`. Test: `dotnet test`.
- Main branch: `main`. Jira project key(s): `TEMP`.

## Repository layout: product vs project code
- `src/Product/`, `tests/Product/` — **shared product code** and its tests, used by every customer. No customer-specific logic, names, or settings.
- `src/Projects/<Customer>/`, `tests/Projects/<Customer>/` — **customer project customisations**. Built on the product's extension points only.
- Solution, build, package and pipeline files at the root belong to the product.
- `database/` — SQL change scripts (stored procedures, functions, views, triggers, tables, site settings), one change
  file and one rollback file per object per ticket. `tests/db/` — the automated database test suite (`run_suite.ps1`).
- `docs/` — technical documentation. `docs/changes/` — one approved plan per Jira ticket.
- Folder-specific rules are in `src/Product/CLAUDE.md` and `src/Projects/CLAUDE.md`.
- <Adjust these paths to your layout; they must match `scripts/ai-workflow/workflow.config.json`.>

## Mandatory workflow (enforced by hooks and CI)
1. **Ticket first.** Work only on a ticket branch created by `/start-ticket <KEY>`:
   `product/<KEY>-description` or `project/<customer>/<KEY>-description`.
2. **Plan before code.** `/plan-change` writes `docs/changes/<KEY>.md` with `Status: Draft`.
   You must never set `Status: Approved` or fill `Approved by:` — only a person does that.
   No code, test, or config file may change until the plan is approved.
3. **Stay in scope.** Change only what the approved plan lists. If you find something else that needs changing,
   stop and say so — propose updating the plan or a separate ticket. Do not "tidy up" unrelated code,
   rename things, or reformat files you were not asked to change.
4. **Respect the boundary.** A PRODUCT ticket never edits customer project folders. A PROJECT ticket edits only its own
   customer's folders — never product code or root build files. A ticket that needs both must be split into two linked
   tickets: PRODUCT first (generic extension point or setting), then PROJECT.
5. **Every commit** message starts with the Jira key: `<KEY> Short imperative summary`. Keep the `Co-Authored-By: Claude`
   trailer so AI-assisted commits stay identifiable.
6. **Before a PR:** build, run tests, run `/review-scope`, then `/create-pr`.
7. Never edit `.claude/`, `CLAUDE.md` files, `.githooks/`, `.github/` or `scripts/ai-workflow/` — those are the team's rules.
8. If the scope guard blocks an edit, never work around it (for example by writing files with shell commands).
   Explain the block and ask the developer.

## C# coding standards
- Follow `.editorconfig`; format only files you changed: `dotnet format --include <files>` (never the whole solution).
- Nullable reference types on; no `!` null-forgiving unless justified in a comment.
- `async`/`await` end to end; no `.Result` or `.Wait()`; pass `CancellationToken` through.
- Dependency injection via constructor; no service locator, no new static mutable state.
- Log with `ILogger<T>` and structured templates (`"Order {OrderId} released"`), never string concatenation.
- Public APIs, message contracts and DB schemas are **backward compatible** unless the plan says otherwise.
- Prefer small methods and existing helpers over new abstractions. Match the style of surrounding code.
- <Add your own: naming, error handling, result types, localisation, etc.>

## Database safety
- Shared databases (dev, QA, production) are **read-only** for you: explore schema, object text and data, never run
  INSERT/UPDATE/DELETE/DDL there. Only a person deploys to them.
- You may run scripts and tests **only on test databases whose name ends in `_Tests`** (setting `dbTestDatabasePattern`).
- Never write a password or connection string into any file; the developer passes it at run time (environment variable).
- EF Core code: schema changes only through migrations in the plan; never `dotnet ef database update`.
- Never copy production data or customer data into code, tests, logs, or Jira.

## SQL changes (stored procedures, views, functions, triggers, tables, settings)
- Every database change is a script in `database/`, listed in the plan's "Database objects" table. Never change a
  shared database directly.
- Naming: `database/<KEY>_<object>.sql` and its rollback `database/<KEY>_<object>_rollback.sql`.
- **Start from the live text.** Export the object's current definition from the shared dev database (read-only) and save
  it unchanged as the rollback file. The change file is that same text plus your change; mark every changed line with
  `-- <KEY> <dd-MM-yyyy>: <why>`. Never rebuild an object from an older file — someone may have changed it since.
- Scripts must be safe to run twice: `CREATE OR ALTER`, `IF NOT EXISTS` for columns, tables, indexes and rule rows.
- New tables or columns: say so in the plan. No foreign keys, no seed data; site values (rules, settings) go in a
  separate `database/<KEY>_<topic>_SiteValues.sql` with an undo line.
- Keep result sets and parameters of existing procedures unchanged unless the plan says otherwise (callers: API, Edge,
  jobs, other procedures — search for them and list them in the plan).
- Prove the change with the database test suite: `tests/db/run_suite.ps1 -WithFile database/<KEY>_<object>.sql`
  (fresh copy of the dev database, change applied, all tests run). Put the summary in the PR.

## Warehouse domain cautions
- Code that commands physical equipment (<conveyors, cranes, shuttles, AMRs, PLC interfaces>) is safety-relevant:
  call it out explicitly in the plan and the PR, and never change timing, interlocks or retry behaviour silently.
- Watch for quantities and units of measure, partial picks, concurrency on stock/locations, and idempotent message handling.

## Tests
- Framework: <xUnit/NUnit/MSTest>, mocks: <Moq/NSubstitute>, assertions: <FluentAssertions/Shouldly>.
- Every behaviour change has a test. C# unit tests never call real databases, devices, or external services.
- Test names: `Method_Scenario_ExpectedResult`.
- SQL changes: a test in `tests/db/<area>/` built from `tests/db/_template.sql` (rolled back, `#TS_Check` per case),
  listed in `tests/db/suite_list.txt`. Rules are in `tests/db/README.md`.
