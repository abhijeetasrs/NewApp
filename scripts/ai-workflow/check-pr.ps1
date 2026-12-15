<#
.SYNOPSIS
  CI gate for the AI-assisted engineering workflow. Run on every pull request.
  Errors (fail the build):
    - branch name does not follow the product/project convention
    - a commit message does not start with the ticket key
    - the plan is missing or not approved, or code was committed before the approved plan
    - a changed file breaks the product/project boundary
    - the PR description is missing the Jira key, change type, scope or tests
    - a SQL script under database/ has no rollback script, or a SQL script is not listed in the plan (v3)
  Warnings (shown, do not fail):
    - a rollback script changed without its change script (v3)
    - changed files not mentioned in the approved plan
    - changes to the workflow rules themselves (CODEOWNERS approval required)

.EXAMPLE
  # In CI
  ./scripts/ai-workflow/check-pr.ps1 -BaseRef origin/main -BranchName $env:BRANCH -PrBody $env:PR_BODY -RequirePrBody
  # Locally before opening a PR (PR description optional)
  ./scripts/ai-workflow/check-pr.ps1 -BaseRef origin/main -PrBodyFile .pr-body.md
#>
param(
    [string] $BaseRef = 'origin/main',
    [string] $BranchName,
    [string] $PrBody,
    [string] $PrBodyFile,
    [switch] $RequirePrBody
)

$ErrorActionPreference = 'Stop'
$repoRoot = "$(git rev-parse --show-toplevel)".Trim()
Import-Module (Join-Path $PSScriptRoot 'ScopeRules.psm1') -Force
$config = Get-WorkflowConfig -RepoRoot $repoRoot

$errors   = New-Object System.Collections.Generic.List[string]
$warnings = New-Object System.Collections.Generic.List[string]

if (-not $BranchName) { $BranchName = "$(git branch --show-current)".Trim() }
if ($PrBodyFile) { $PrBody = Get-Content -Raw -LiteralPath $PrBodyFile }
# PR bodies edited in the GitHub web form use CRLF; the section regexes below expect LF.
if ($PrBody) { $PrBody = $PrBody -replace "`r`n", "`n" -replace "`r", "`n" }

# 1. Branch convention
$ctx = Get-ChangeContext -Branch $BranchName -Config $config
if ($null -eq $ctx) {
    $errors.Add("Branch '$BranchName' does not follow product/<KEY>-description or project/<customer>/<KEY>-description.")
}
else {
    $customerText = ''
    if ($ctx.Customer) { $customerText = " | customer: $($ctx.Customer)" }
    Write-Host "Ticket $($ctx.JiraKey) | type: $($ctx.Type)$customerText"
    $planRel = Get-PlanRelPath -Config $config -JiraKey $ctx.JiraKey

    # 2. Commits carry the ticket key
    $keyPrefix = '^' + [regex]::Escape($ctx.JiraKey) + '[ :]'
    foreach ($c in @(git log --no-merges --format='%h %s' "$BaseRef..HEAD")) {
        if (-not $c) { continue }
        $subject = $c.Substring($c.IndexOf(' ') + 1)
        if ($subject -notmatch $keyPrefix -and $subject -notmatch '^(Revert|fixup!|squash!)') {
            $errors.Add("Commit '$c' does not start with $($ctx.JiraKey).")
        }
    }

    # 3. Approved plan, committed before any code
    $problem = Get-PlanProblem -RepoRoot $repoRoot -Config $config -JiraKey $ctx.JiraKey
    if ($problem) { $errors.Add("Plan ${planRel}: $problem.") }
    else {
        $approvedAt = $null
        foreach ($sha in @(git rev-list --reverse --no-merges "$BaseRef..HEAD")) {
            if (-not $sha) { continue }
            $files = @(git diff-tree --no-commit-id --name-only -r --no-renames $sha | Where-Object { $_ })
            $code  = @($files | Where-Object { $_ -ne $planRel -and -not (Test-IsUnrestrictedPath -RelPath $_ -Config $config) })
            if ($code.Count -gt 0) {
                $short = $sha.Substring(0, 8)
                $errors.Add("Commit $short changes $($code[0]) before the approved plan was committed. Commit the approved plan first (/implement does this).")
                break
            }
            $inTree = "$(git ls-tree --name-only $sha -- $planRel)".Trim()
            if ($inTree) {
                $text = (@(git show "${sha}:$planRel") -join "`n")
                if ($null -eq (Get-PlanTextProblem -Text $text -Config $config)) { $approvedAt = $sha; break }
            }
        }
        if ($approvedAt) { Write-Host "Approved plan committed in $($approvedAt.Substring(0, 8))." }
    }

    # 4. Scope of every changed file (both sides of renames)
    $changed = @(git diff --name-only --no-renames "$BaseRef...HEAD" | Where-Object { $_ })
    $planText = ''
    $planFile = Join-Path $repoRoot $planRel
    if (Test-Path -LiteralPath $planFile) { $planText = Get-Content -Raw -LiteralPath $planFile }
    foreach ($f in $changed) {
        if (Test-IsProtectedPath -RelPath $f -Config $config) {
            $warnings.Add("Workflow file changed: $f (requires team lead approval via CODEOWNERS).")
            continue
        }
        $reason = Test-ChangeScope -RelPath $f -Context $ctx -Config $config -RepoRoot $repoRoot -SkipProtected -SkipPlanCheck
        if ($reason) { $errors.Add($reason); continue }

        # Traceability: is the file mentioned in the approved plan?
        if ($f -ne $planRel -and -not (Test-IsUnrestrictedPath -RelPath $f -Config $config) -and $planText) {
            $leaf = Split-Path -Path $f -Leaf
            if ($planText.IndexOf($f, [StringComparison]::OrdinalIgnoreCase) -lt 0 -and
                $planText.IndexOf($leaf, [StringComparison]::OrdinalIgnoreCase) -lt 0) {
                $warnings.Add("Not mentioned in the plan: $f (explain it under 'Scope' in the PR).")
            }
        }
    }
    Write-Host "Files changed: $($changed.Count)"

    # 4b. SQL scripts: rollback script present, both listed in the plan (v3)
    foreach ($p in (Get-DbScriptProblem -ChangedFiles $changed -Config $config -PlanText $planText -RepoRoot $repoRoot)) {
        if ($p.Level -eq 'Error') { $errors.Add($p.Message) } else { $warnings.Add($p.Message) }
    }
}

# 5. PR description
function Get-Section([string] $Body, [string] $Heading) {
    $pattern = '(?ims)^##[ \t]*' + [regex]::Escape($Heading) + '[ \t]*$(.*?)(?=^##\s|\z)'
    $m = [regex]::Match($Body, $pattern)
    if ($m.Success) { return ([regex]::Replace($m.Groups[1].Value, '(?s)<!--.*?-->', '')).Trim() }
    return $null
}

if ($PrBody -and $PrBody.Trim()) {
    if ($ctx -and $PrBody -notmatch [regex]::Escape($ctx.JiraKey)) {
        $errors.Add("PR description does not mention $($ctx.JiraKey).")
    }
    $type = Get-Section $PrBody 'Change type'
    if ($null -eq $type) { $errors.Add("PR description is missing the 'Change type' section.") }
    else {
        $product = $type -match '(?im)^\s*-\s*\[x\]\s*Product'
        $project = $type -match '(?im)^\s*-\s*\[x\]\s*Project'
        if ($product -eq $project) { $errors.Add('Tick exactly one change type (Product or Project) in the PR description.') }
        elseif ($ctx -and (($ctx.Type -eq 'product') -ne $product)) {
            $errors.Add("PR change type does not match the branch ($($ctx.Type)).")
        }
    }
    foreach ($s in @('What changed and why', 'Scope', 'Tests')) {
        if (-not (Get-Section $PrBody $s)) { $errors.Add("PR section '$s' is missing or empty.") }
    }
    $tests = Get-Section $PrBody 'Tests'
    if ($tests -and $tests -notmatch '(?i)\[x\]') { $errors.Add("Tick at least one item under 'Tests'.") }
}
elseif ($RequirePrBody) {
    $errors.Add('The PR description is empty. Use the PR template (or /create-pr).')
}
else {
    $warnings.Add('No PR description supplied; description checks skipped.')
}

foreach ($w in $warnings) { Write-Host "WARNING: $w" }
if ($errors.Count -gt 0) {
    foreach ($e in $errors) { Write-Host "ERROR: $e" }
    Write-Host "$($errors.Count) problem(s) found."
    exit 1
}
Write-Host 'All workflow checks passed.'
exit 0
