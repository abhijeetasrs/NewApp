# Shared rules for the AI-assisted engineering workflow.
# Used by the Claude Code hook (scope-guard.ps1) and by CI (check-pr.ps1),
# so the same rules apply to AI edits on a laptop and to every pull request.
# Works on Windows PowerShell 5.1 and PowerShell 7+. Tests: ScopeRules.Tests.ps1 (Pester 5).
#
# Path classes (configured in workflow.config.json):
#   productPaths       shared product code and its tests          -> product tickets only
#   projectRoots       roots holding one folder per customer       -> that customer's project tickets only
#   sharedPaths        e.g. docs/                                  -> any ticket
#   anything else      solution, build props, packages, pipelines  -> treated as PRODUCT (project tickets may not touch it)
#   planFolder         one plan per ticket                         -> Claude may draft its own ticket's plan, never approve it
#   unrestrictedPaths  release notes, local PR draft               -> no ticket needed
#   protectedPaths     the workflow rules themselves               -> people only (CODEOWNERS)

Set-StrictMode -Version Latest

$script:StatusApprovedPattern = '(?im)^\s*Status:\s*Approved\b'
$script:ApprovedByPattern     = '(?im)^\s*Approved by:[ \t]*(\S[^\r\n]*?)\s*$'
# An approver name or date filled in by Claude (even with Status: Draft) would let a person "approve" by flipping
# Status only, under someone else's name. Claude must leave both lines empty.
$script:ApprovalFieldsPattern = '(?im)^\s*Approved (by|on):[ \t]*\S'

function Get-ConfigList {
    param($Config, [string] $Name)
    # The leading comma keeps an empty list as an empty array; without it PowerShell returns $null,
    # and .Count on $null throws under StrictMode (which blocked every edit when planApprovers was empty).
    if ($Config.PSObject.Properties.Name -contains $Name) { return ,@($Config.$Name | Where-Object { $_ }) }
    return ,@()
}

function Get-WorkflowConfig {
    param([Parameter(Mandatory)] [string] $RepoRoot)
    $path = Join-Path $RepoRoot 'scripts/ai-workflow/workflow.config.json'
    return (Get-Content -Raw -Path $path | ConvertFrom-Json)
}

# Branch conventions:
#   product/<JIRA-KEY>-short-description
#   project/<customer>/<JIRA-KEY>-short-description
function Get-ChangeContext {
    param([string] $Branch, [Parameter(Mandatory)] $Config)
    if (-not $Branch) { return $null }
    $key = $Config.jiraKeyPattern
    $productPattern = '^product/(' + $key + ')(-|$)'
    $projectPattern = '^project/([A-Za-z0-9_.-]+)/(' + $key + ')(-|$)'
    if ($Branch -cmatch $productPattern) {
        return [pscustomobject]@{ Type = 'product'; JiraKey = $Matches[1]; Customer = $null; Branch = $Branch }
    }
    if ($Branch -cmatch $projectPattern) {
        return [pscustomobject]@{ Type = 'project'; JiraKey = $Matches[2]; Customer = $Matches[1]; Branch = $Branch }
    }
    return $null
}

function ConvertTo-RepoRelativePath {
    param([Parameter(Mandatory)] [string] $Path, [Parameter(Mandatory)] [string] $RepoRoot)
    $p    = $Path -replace '\\', '/'
    $root = ($RepoRoot -replace '\\', '/').TrimEnd('/') + '/'
    if ($p.StartsWith($root, [StringComparison]::OrdinalIgnoreCase)) { $p = $p.Substring($root.Length) }
    if ($p.StartsWith('./')) { $p = $p.Substring(2) }
    return $p
}

function Test-PathPrefix {
    param([string] $Path, [string[]] $Prefixes)
    foreach ($pre in $Prefixes) {
        if ($pre -and $Path.StartsWith($pre, [StringComparison]::OrdinalIgnoreCase)) { return $true }
    }
    return $false
}

function Test-IsProtectedPath {
    param([Parameter(Mandatory)] [string] $RelPath, [Parameter(Mandatory)] $Config)
    $leaf = Split-Path -Path $RelPath -Leaf
    return ((Test-PathPrefix $RelPath (Get-ConfigList $Config 'protectedPaths')) -or ($leaf -ieq 'CLAUDE.md') -or ($leaf -ieq 'CLAUDE.local.md'))
}

function Test-IsUnrestrictedPath {
    param([Parameter(Mandatory)] [string] $RelPath, [Parameter(Mandatory)] $Config)
    return (Test-PathPrefix $RelPath (Get-ConfigList $Config 'unrestrictedPaths'))
}

function Get-PlanRelPath {
    param([Parameter(Mandatory)] $Config, [Parameter(Mandatory)] [string] $JiraKey)
    return ($Config.planFolder.TrimEnd('/') + '/' + $JiraKey + '.md')
}

function Test-TextMarksApproved {
    param([string] $Text)
    return [bool]($Text -and ($Text -match $script:StatusApprovedPattern))
}

# Returns $null when the plan text is a valid approval, otherwise what is missing.
function Get-PlanTextProblem {
    param([string] $Text, [Parameter(Mandatory)] $Config)
    if (-not $Text) { return 'the plan file does not exist' }
    if ($Text -notmatch $script:StatusApprovedPattern) { return "the plan does not say 'Status: Approved'" }
    $m = [regex]::Match($Text, $script:ApprovedByPattern)
    if (-not $m.Success) { return "the plan has no name after 'Approved by:'" }
    $approver  = $m.Groups[1].Value.Trim()
    $approvers = Get-ConfigList $Config 'planApprovers'
    if ($approvers.Count -gt 0 -and -not ($approvers | Where-Object { $_ -ieq $approver })) {
        return "'$approver' is not in planApprovers in workflow.config.json"
    }
    return $null
}

function Get-PlanProblem {
    param([Parameter(Mandatory)] [string] $RepoRoot, [Parameter(Mandatory)] $Config, [Parameter(Mandatory)] [string] $JiraKey)
    $file = Join-Path $RepoRoot (Get-PlanRelPath -Config $Config -JiraKey $JiraKey)
    $text = $null
    if (Test-Path -LiteralPath $file) { $text = Get-Content -Raw -LiteralPath $file }
    return (Get-PlanTextProblem -Text $text -Config $Config)
}

function Test-PlanApproved {
    param([Parameter(Mandatory)] [string] $RepoRoot, [Parameter(Mandatory)] $Config, [Parameter(Mandatory)] [string] $JiraKey)
    return ($null -eq (Get-PlanProblem -RepoRoot $RepoRoot -Config $Config -JiraKey $JiraKey))
}

# Returns $null when the change is allowed, otherwise the reason it is not.
#   -ToolName / -NewContent are passed by the Claude Code hook (local edits).
#   -SkipProtected is used by CI, where people may legitimately change workflow files
#   (CODEOWNERS then requires the team lead's approval).
#   -SkipPlanCheck is used by CI, which checks the plan separately (and its order in history).
function Test-ChangeScope {
    param(
        [Parameter(Mandatory)] [string] $RelPath,
        $Context,
        [Parameter(Mandatory)] $Config,
        [Parameter(Mandatory)] [string] $RepoRoot,
        [string] $ToolName,
        [string] $NewContent,
        [switch] $SkipProtected,
        [switch] $SkipPlanCheck
    )

    # Files outside the repository (scratch files etc.) are not governed here.
    if ([System.IO.Path]::IsPathRooted($RelPath)) { return $null }

    if (-not $SkipProtected -and (Test-IsProtectedPath -RelPath $RelPath -Config $Config)) {
        return "'$RelPath' is part of the shared AI workflow rules. It must be changed by a person and approved by the team lead."
    }

    if (Test-IsUnrestrictedPath -RelPath $RelPath -Config $Config) { return $null }

    if ($null -eq $Context) {
        return "The current branch is not a ticket branch. Run /start-ticket <JIRA-KEY> first. Branches must be named product/<KEY>-description or project/<customer>/<KEY>-description."
    }

    $key      = $Context.JiraKey
    $planPath = Get-PlanRelPath -Config $Config -JiraKey $key

    # The plan file for this ticket: Claude may draft it, but never approve it.
    if ($RelPath -ieq $planPath) {
        if ($ToolName -and $ToolName -ne 'Write') {
            return "Rewrite the plan file in full with the Write tool (partial edits to $planPath are not allowed)."
        }
        if (Test-TextMarksApproved $NewContent) {
            return "Only a person may approve a plan. Write it with 'Status: Draft' and ask the developer to review $planPath and set 'Status: Approved' and 'Approved by:' themselves. (Rewriting an approved plan always needs a new approval.)"
        }
        if ($NewContent -and ($NewContent -match $script:ApprovalFieldsPattern)) {
            return "Leave 'Approved by:' and 'Approved on:' empty in $planPath. Only the approver fills them in."
        }
        return $null
    }
    if (Test-PathPrefix $RelPath @($Config.planFolder)) {
        return "'$RelPath' is the plan of a different ticket. This branch is for $key."
    }

    # Everything else needs an approved plan first.
    if (-not $SkipPlanCheck) {
        $problem = Get-PlanProblem -RepoRoot $RepoRoot -Config $Config -JiraKey $key
        if ($problem) {
            return "The plan for $key is not approved ($problem). Run /plan-change; then the developer reviews $planPath and sets 'Status: Approved' and 'Approved by: <name>' before any code is changed."
        }
    }

    if (Test-PathPrefix $RelPath (Get-ConfigList $Config 'sharedPaths')) { return $null }

    $projectRoot = $null
    foreach ($r in (Get-ConfigList $Config 'projectRoots')) {
        if (Test-PathPrefix $RelPath @($r)) { $projectRoot = $r; break }
    }
    $inProduct = Test-PathPrefix $RelPath (Get-ConfigList $Config 'productPaths')

    if ($Context.Type -eq 'product') {
        if ($projectRoot) {
            return "$key is a PRODUCT change, but '$RelPath' is customer-specific project code. Keep product changes generic; if a customer project must also change, raise a separate, linked PROJECT ticket."
        }
        return $null
    }

    # Project ticket: only its own customer folders (plus shared paths).
    if ($projectRoot) {
        $own = $projectRoot.TrimEnd('/') + '/' + $Context.Customer + '/'
        if (Test-PathPrefix $RelPath @($own)) { return $null }
        return "'$RelPath' belongs to a different customer project. This branch may only change $($Context.Customer)'s folders."
    }
    if ($inProduct) {
        return "$key is a PROJECT change for '$($Context.Customer)', but '$RelPath' is shared product code. Use the product's extension points, or stop and propose a separate, linked PRODUCT ticket."
    }
    return "$key is a PROJECT change, but '$RelPath' is a shared file (solution, build, package or pipeline file) owned by the product. Stop and propose a PRODUCT ticket, or ask the team lead to add a narrow exception to sharedPaths."
}

# ---------------------------------------------------------------------------------------------------------------
# Database rules (v3). Used by db-guard.ps1 (Claude's shell commands and file edits) and check-pr.ps1 (CI).
#   dbFolder               folder name holding SQL change scripts (also matched inside customer folders, e.g.
#                          src/Projects/Acme/database/)                                   default 'database/'
#   dbRollbackSuffix       rollback script = change script name + this suffix          default '_rollback.sql'
#   dbNoRollbackPattern    scripts that carry their own undo line instead of a rollback default '_SiteValues\.sql$'
#   dbTestDatabasePattern  databases Claude may change (scripts, tests)                 default '_Tests$'
# ---------------------------------------------------------------------------------------------------------------

function Get-ConfigValue {
    param($Config, [string] $Name, [string] $Default)
    if ($Config -and ($Config.PSObject.Properties.Name -contains $Name) -and $Config.$Name) { return [string]$Config.$Name }
    return $Default
}

# Read-only system procedures that may run on any database.
$script:DbReadOnlyProcPattern = '(?i)\bEXEC(UTE)?\s+(\[?(dbo|sys)\]?\.)?\[?(sp_helptext|sp_help|sp_helpindex|sp_helpconstraint|sp_columns|sp_who2?|sp_spaceused|sp_depends|xp_fixeddrives)\]?\b'
# Anything that changes data, schema, jobs or the server - or runs code whose effect is unknown.
$script:DbWritePattern = '(?i)\b(INSERT|UPDATE|DELETE|MERGE|TRUNCATE|CREATE|ALTER|DROP|EXEC|EXECUTE|GRANT|REVOKE|DENY|BACKUP|RESTORE|DBCC|INTO|sp_executesql|sp_rename|sp_configure|sp_start_job|sp_update_job|sp_add\w*|sp_delete\w*|xp_cmdshell)\b'

function Get-DbNamesInCommand {
    param([string] $Command)
    $context = New-Object System.Collections.Generic.List[string]
    $target  = New-Object System.Collections.Generic.List[string]
    $patterns = @(
        '(?:^|[\s;|&(])(?-i:-d)(?!atabase)\s*(?:"([^"]+)"|''([^'']+)''|([^\s"'';|&)]+))',            # sqlcmd -d name / -dname
        '(?i)-Database\s+(?:"([^"]+)"|''([^'']+)''|([^\s"'';|&)]+))',                    # Invoke-Sqlcmd -Database
        '(?i)\b(?:Database|Initial Catalog)\s*=\s*(?:"([^"]+)"|''([^'']+)''|([^;"'']+))', # connection strings
        '(?i)\bUSE\s+(?:\[([^\]]+)\]|"([^"]+)"|([A-Za-z0-9_]+))'                          # USE name
    )
    foreach ($p in $patterns) {
        foreach ($m in [regex]::Matches($Command, $p)) {
            $v = ($m.Groups[1].Value + $m.Groups[2].Value + $m.Groups[3].Value).Trim()
            if ($v) { $context.Add($v) }
        }
    }
    foreach ($m in [regex]::Matches($Command, '(?i)\b(?:ALTER|DROP|RESTORE|BACKUP|CREATE)\s+DATABASE\s+(?:\[([^\]]+)\]|([A-Za-z0-9_]+))')) {
        $target.Add(($m.Groups[1].Value + $m.Groups[2].Value).Trim())
    }
    return [pscustomobject]@{ Context = @($context); Target = @($target) }
}

# Returns $null when the shell command is allowed, otherwise the reason it is blocked.
# Rules: commands that do not call sqlcmd / Invoke-Sqlcmd are not checked. Read-only queries may run on any database.
# Anything that writes (or runs a script file) is allowed only when every database it names matches
# dbTestDatabasePattern. Passwords on the command line are never allowed (use $env:SQLCMDPASSWORD).
function Test-DbCommand {
    param([string] $Command, $Config)
    if (-not $Command) { return $null }
    if ($Command -notmatch '(?i)\b(sqlcmd|Invoke-Sqlcmd)\b') { return $null }

    if ($Command -cmatch '(?i:\bsqlcmd\b)[^\r\n|;]*\s-P\s*\S' -or
        $Command -match '(?i)\bInvoke-Sqlcmd\b[^\r\n|;]*\s-Password\s+\S' -or
        $Command -match '(?i)\b(Password|Pwd)\s*=\s*(?![''"]?[$<*.%{])[^;''"\s]{3,}') {
        return 'Do not put a password on the command line. Use a trusted connection or $env:SQLCMDPASSWORD set by the developer.'
    }

    $testPattern = Get-ConfigValue $Config 'dbTestDatabasePattern' '_Tests$'
    $scan = [regex]::Replace($Command, $script:DbReadOnlyProcPattern, ' ')
    $runsFile = ($Command -cmatch '(?:^|\s)-i\s') -or ($Command -match '(?:^|\s)-InputFile\s')
    $writes   = $runsFile -or ($scan -match $script:DbWritePattern)
    if (-not $writes) { return $null }

    $names = Get-DbNamesInCommand $Command
    $all = @($names.Target)
    # 'master' is only the connection for database-level statements (RESTORE / DROP DATABASE ...);
    # in that case the statement targets decide.
    $all += @($names.Context | Where-Object { -not ($names.Target.Count -gt 0 -and $_ -ieq 'master') })
    $what = 'runs a script file'
    if (-not $runsFile) { $what = "changes data or objects ('" + ([regex]::Match($scan, $script:DbWritePattern).Value) + "')" }
    if ($all.Count -eq 0) {
        return "This SQL command $what but names no database. Changes are allowed only on databases matching '$testPattern' (add -d <name>_Tests). Shared databases are read-only; a person deploys to them."
    }
    $shared = @($all | Where-Object { $_ -notmatch $testPattern } | Select-Object -Unique)
    if ($shared.Count -gt 0) {
        return "This SQL command $what on '$($shared -join "', '")'. Only databases matching '$testPattern' may be changed by Claude; shared databases are read-only and a person deploys to them. Write the change as a script under database/ and test it with run_suite.ps1 -WithFile."
    }
    return $null
}

# Returns $null when the text has no credentials, otherwise what was found. Used for file edits.
function Test-TextHasSecret {
    param([string] $Text)
    if (-not $Text) { return $null }
    if ($Text -match '(?i)SQLCMDPASSWORD\s*=\s*[''"]?(?![$<*.%{])[^''"\s;]{3,}') { return 'a SQLCMDPASSWORD value' }
    if ($Text -match '(?i)\b(Password|Pwd)\s*=\s*[''"]?(?![$<*.%{])[^;''"\s]{3,}') { return 'a Password= value' }
    if ($Text -cmatch '(?m)(?i:\bsqlcmd\b)[^\r\n]*\s-P\s*[''"]?(?![$<*.%{])[^\s''"]{3,}') { return 'a sqlcmd -P password' }
    return $null
}

function Test-IsDbScript {
    param([string] $RelPath, $Config)
    $folder = (Get-ConfigValue $Config 'dbFolder' 'database/').Trim('/')
    $p = $RelPath -replace '\\', '/'
    if ($p -notmatch '(?i)\.sql$') { return $false }
    return ($p.StartsWith("$folder/", [StringComparison]::OrdinalIgnoreCase) -or
            $p.IndexOf("/$folder/", [StringComparison]::OrdinalIgnoreCase) -ge 0)
}

# Checks the SQL scripts changed in a branch. Returns objects with Level (Error / Warning) and Message.
#   - every change script has its rollback script (except dbNoRollbackPattern, e.g. _SiteValues.sql);
#   - change and rollback scripts are both named in the approved plan;
#   - a rollback script changed without its change script is a warning.
# Deleted scripts are skipped.
function Get-DbScriptProblem {
    param([string[]] $ChangedFiles, [Parameter(Mandatory)] $Config, [string] $PlanText, [Parameter(Mandatory)] [string] $RepoRoot)
    $out = New-Object System.Collections.Generic.List[object]
    $suffix  = Get-ConfigValue $Config 'dbRollbackSuffix' '_rollback.sql'
    $noRb    = Get-ConfigValue $Config 'dbNoRollbackPattern' '_SiteValues\.sql$'
    $changed = @($ChangedFiles | Where-Object { $_ } | ForEach-Object { $_ -replace '\\', '/' })

    function Add-Problem([string] $Level, [string] $Message) { $out.Add([pscustomobject]@{ Level = $Level; Message = $Message }) }
    function Test-InPlan([string] $Rel) {
        if (-not $PlanText) { return $true }      # missing plan is reported elsewhere
        $leaf = Split-Path -Path $Rel -Leaf
        return ($PlanText.IndexOf($Rel, [StringComparison]::OrdinalIgnoreCase) -ge 0 -or
                $PlanText.IndexOf($leaf, [StringComparison]::OrdinalIgnoreCase) -ge 0)
    }

    foreach ($f in $changed) {
        if (-not (Test-IsDbScript -RelPath $f -Config $Config)) { continue }
        if (-not (Test-Path -LiteralPath (Join-Path $RepoRoot $f))) { continue }

        if ($f.EndsWith($suffix, [StringComparison]::OrdinalIgnoreCase)) {
            $main = $f.Substring(0, $f.Length - $suffix.Length) + '.sql'
            if (-not ($changed | Where-Object { $_ -ieq $main })) {
                Add-Problem 'Warning' "Rollback script $f changed without its change script $main."
            }
            if (-not (Test-InPlan $f)) { Add-Problem 'Error' "Rollback script $f is not listed in the plan's Database objects table." }
            continue
        }
        if (-not (Test-InPlan $f)) { Add-Problem 'Error' "SQL script $f is not listed in the plan's Database objects table." }
        if ($noRb -and $f -match $noRb) { continue }
        $rb = $f.Substring(0, $f.Length - 4) + $suffix
        if (-not (Test-Path -LiteralPath (Join-Path $RepoRoot $rb))) {
            Add-Problem 'Error' "SQL script $f has no rollback script $rb (save the object's live text before the change as the rollback)."
        }
    }
    # Windows PowerShell 5.1 fails on @() over this list ("Argument types do not match"); return a plain array.
    [object[]] $result = $out.ToArray()
    return ,$result
}

Export-ModuleMember -Function Get-WorkflowConfig, Get-ChangeContext, ConvertTo-RepoRelativePath, Test-PathPrefix, `
    Test-IsProtectedPath, Test-IsUnrestrictedPath, Get-PlanRelPath, Test-TextMarksApproved, Get-PlanTextProblem, `
    Get-PlanProblem, Test-PlanApproved, Test-ChangeScope, `
    Get-DbNamesInCommand, Test-DbCommand, Test-TextHasSecret, Test-IsDbScript, Get-DbScriptProblem
