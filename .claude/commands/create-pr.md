---
description: Check the branch and prepare a pull request with Jira reference, scope, tests and approvals
---
Prepare the pull request for the current branch.

1. If `/review-scope` has not been run since the last commit, run it first and stop if its verdict is "Needs changes".
   The verdict is about the final diff against the base; commits that were later reverted on the branch do not block
   the PR. Suggest fixes only as new commits — never `git rebase`, `git reset --hard` or force-push.
2. Run `dotnet build` and the relevant `dotnet test` projects. If anything fails, STOP and report.
   If the branch changes files under `database/`, run `tests/db/run_suite.ps1 -WithFile <script>` on the `*_Tests`
   database (unless `/implement` or `/gen-tests` already ran it after the last commit). A failure caused by the change
   is a STOP; an out-of-date test or data drift must be explained in the description.
3. Fill in `.github/pull_request_template.md` from the approved plan, the diff, the test results and the
   `/review-scope` findings:
   - Jira key and plan path; tick exactly one change type (and the customer for project changes);
   - "What changed and why" in plain language; "Scope" lists any file changed that is not in the plan, with the reason;
   - tick only the test boxes that were actually done, and paste the test summary under Results;
   - fill Impact honestly (migration, configuration, equipment/safety behaviour, breaking change);
   - "Database deployment": every `database/` script with its rollback, in the order a person must run them, or
     "none"; paste the database suite summary under Results;
   - leave "I have reviewed every AI-generated line" UNTICKED — the developer ticks it;
   - one release-note line written for operations/customer readers.
   Save it to `.pr-body.md` in the repository root (git-ignored; never commit it).
4. Run `powershell -NoProfile -File scripts/ai-workflow/check-pr.ps1 -BaseRef origin/<base> -PrBodyFile .pr-body.md`
   (base = the branch this ticket started from). Fix anything it reports in the description. If it reports code,
   commit or scope problems, STOP and tell the developer. Show its warnings too.
5. Show the developer the description. Only after they confirm:
   - push the branch and create the PR against the same base branch, with `gh pr create --body-file .pr-body.md`
     (GitHub) or `az repos pr create` (Azure DevOps) if available; otherwise tell them to paste the description;
   - in Jira: put the release-note line in the ticket's **Release Note** field (or a comment headed "Release note" if
     the field does not exist), add a comment with the PR link, and move the ticket to the review status if they ask.
