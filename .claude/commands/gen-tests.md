---
description: Generate tests for the current change and list the regression tests to run
argument-hint: "[file, class or area - optional]"
---
Create tests for the change on the current branch. Focus area from the developer (optional): $ARGUMENTS

1. Read the approved plan `docs/changes/<KEY>.md` and the diff (`git diff origin/<base>...HEAD`, base usually `main`).
2. Hand the work to the **test-writer** subagent with: the plan's test plan, the changed files, and the focus area.
3. When it finishes, report:
   - tests added or changed (file and test names) and the result of running them;
   - the **regression set**: existing test projects/classes that cover the changed code and its callers, with the exact
     `dotnet test --filter ...` commands to run them, and whether they passed;
   - for database changes: the new `tests/db/` files and their `suite_list.txt` tier, and the result of
     `tests/db/run_suite.ps1 -WithFile <script>` (summary line plus each failing check and its cause);
   - behaviour that could not be covered by automated tests and should be checked manually (especially
     equipment interfaces, timing and concurrency).
