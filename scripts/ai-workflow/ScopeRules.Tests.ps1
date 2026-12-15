# Pester 5 tests for the workflow rules. Run before the pilot and after any rule change:
#   Install-Module Pester -MinimumVersion 5.0 -Scope CurrentUser   (once)
#   Invoke-Pester ./scripts/ai-workflow/ScopeRules.Tests.ps1 -Output Detailed
# The tests use their own config so they do not depend on your repository layout.

BeforeAll {
    Import-Module (Join-Path $PSScriptRoot 'ScopeRules.psm1') -Force

    $script:root = Join-Path ([IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString())
    New-Item -ItemType Directory -Force -Path (Join-Path $root 'docs/changes') | Out-Null

    $script:config = [pscustomobject]@{
        mainBranch        = 'main'
        jiraKeyPattern    = '[A-Z][A-Z0-9]+-[0-9]+'
        productPaths      = @('src/Product/', 'tests/Product/')
        projectRoots      = @('src/Projects/', 'tests/Projects/')
        sharedPaths       = @('docs/')
        planFolder        = 'docs/changes/'
        unrestrictedPaths = @('docs/release-notes/', '.pr-body.md')
        protectedPaths    = @('.claude/', '.githooks/', '.github/', 'scripts/ai-workflow/', '.mcp.json')
        planApprovers     = @()
    }

    function Set-Plan([string] $Key, [string] $Status, [string] $By) {
        Set-Content -Path (Join-Path $root "docs/changes/$Key.md") -Value "# $Key`nStatus: $Status`nApproved by: $By`nApproved on:`n"
    }
    function Check([string] $Path, [string] $Branch, [string] $Tool = 'Edit', [string] $Content = '') {
        $ctx = Get-ChangeContext -Branch $Branch -Config $config
        Test-ChangeScope -RelPath $Path -Context $ctx -Config $config -RepoRoot $root -ToolName $Tool -NewContent $Content
    }

    $script:P  = 'product/WMS-1-fix-rounding'
    $script:PJ = 'project/Acme/WMS-2-label-layout'
    Set-Plan 'WMS-1' 'Approved' 'Jane Lead'
    Set-Plan 'WMS-2' 'Approved' 'Jane Lead'
}

AfterAll { Remove-Item -Recurse -Force $root -ErrorAction SilentlyContinue }

Describe 'Branch convention' {
    It 'reads product branches'  { (Get-ChangeContext -Branch $P -Config $config).Type | Should -Be 'product' }
    It 'reads project branches'  {
        $c = Get-ChangeContext -Branch $PJ -Config $config
        $c.Type | Should -Be 'project'; $c.Customer | Should -Be 'Acme'; $c.JiraKey | Should -Be 'WMS-2'
    }
    It 'rejects other branches'  { Get-ChangeContext -Branch 'feature/foo' -Config $config | Should -BeNullOrEmpty }
    It 'blocks code edits off a ticket branch' { Check 'src/Product/A.cs' 'main' | Should -Match 'not a ticket branch' }
}

Describe 'Plan approval' {
    It 'blocks code while the plan is a draft' {
        Set-Plan 'WMS-3' 'Draft' ''
        Check 'src/Product/A.cs' 'product/WMS-3-x' | Should -Match 'not approved'
    }
    It 'blocks code when Approved by is empty' {
        Set-Plan 'WMS-4' 'Approved' ''
        Check 'src/Product/A.cs' 'product/WMS-4-x' | Should -Match 'Approved by'
    }
    It 'allows Claude to write a draft plan'       { Check 'docs/changes/WMS-3.md' 'product/WMS-3-x' 'Write' "Status: Draft`n" | Should -BeNullOrEmpty }
    It 'blocks Claude approving a plan'           { Check 'docs/changes/WMS-3.md' 'product/WMS-3-x' 'Write' "Status: Approved`n" | Should -Match 'Only a person' }
    It 'blocks partial edits to the plan'         { Check 'docs/changes/WMS-3.md' 'product/WMS-3-x' 'Edit' 'Approved' | Should -Match 'Write tool' }
    It "blocks editing another ticket's plan"     { Check 'docs/changes/WMS-9.md' $P 'Write' 'x' | Should -Match 'different ticket' }
    It 'allows a draft plan with empty approval lines (CRLF)' {
        Check 'docs/changes/WMS-3.md' 'product/WMS-3-x' 'Write' "Status: Draft`r`nApproved by:`r`nApproved on:  `r`n" | Should -BeNullOrEmpty
    }
    It 'blocks Claude pre-filling the approver name' {
        Check 'docs/changes/WMS-3.md' 'product/WMS-3-x' 'Write' "Status: Draft`nApproved by: Jane Lead`nApproved on:`n" | Should -Match 'Leave'
    }
    It 'blocks Claude pre-filling the approval date' {
        Check 'docs/changes/WMS-3.md' 'product/WMS-3-x' 'Write' "Status: Draft`nApproved by:`nApproved on: 2026-12-10`n" | Should -Match 'Leave'
    }
    It 'accepts any approver when planApprovers is empty or missing' {
        $config.planApprovers = @()
        Check 'src/Product/A.cs' $P | Should -BeNullOrEmpty
        $noList = $config | Select-Object * -ExcludeProperty planApprovers
        $ctx = Get-ChangeContext -Branch $P -Config $noList
        Test-ChangeScope -RelPath 'src/Product/A.cs' -Context $ctx -Config $noList -RepoRoot $root | Should -BeNullOrEmpty
    }
    It 'handles empty path lists in the config' {
        $empty = $config | Select-Object *
        $empty.sharedPaths = @(); $empty.unrestrictedPaths = @(); $empty.projectRoots = @()
        $ctx = Get-ChangeContext -Branch $P -Config $empty
        Test-ChangeScope -RelPath 'src/Product/A.cs' -Context $ctx -Config $empty -RepoRoot $root | Should -BeNullOrEmpty
    }
    It 'enforces planApprovers when configured' {
        $config.planApprovers = @('Jane Lead')
        Set-Plan 'WMS-5' 'Approved' 'Joe Dev'
        Check 'src/Product/A.cs' 'product/WMS-5-x' | Should -Match 'planApprovers'
        Check 'src/Product/A.cs' $P | Should -BeNullOrEmpty
        $config.planApprovers = @()
    }
}

Describe 'Product ticket boundaries' {
    It 'allows product code'          { Check 'src/Product/Picking/PickService.cs' $P | Should -BeNullOrEmpty }
    It 'allows product tests'         { Check 'tests/Product/PickServiceTests.cs' $P | Should -BeNullOrEmpty }
    It 'allows shared build files'    { Check 'Directory.Build.props' $P | Should -BeNullOrEmpty }
    It 'blocks project code'          { Check 'src/Projects/Acme/Rules.cs' $P | Should -Match 'PRODUCT change' }
    It 'blocks project tests'         { Check 'tests/Projects/Acme/RulesTests.cs' $P | Should -Match 'PRODUCT change' }
}

Describe 'Project ticket boundaries' {
    It 'allows own project code (case-insensitive)' { Check 'src/Projects/acme/Rules.cs' $PJ | Should -BeNullOrEmpty }
    It 'allows own project tests'     { Check 'tests/Projects/Acme/RulesTests.cs' $PJ | Should -BeNullOrEmpty }
    It 'allows docs'                  { Check 'docs/acme-labels.md' $PJ | Should -BeNullOrEmpty }
    It 'blocks product code'          { Check 'src/Product/Picking/PickService.cs' $PJ | Should -Match 'shared product code' }
    It 'blocks product tests'         { Check 'tests/Product/PickServiceTests.cs' $PJ | Should -Match 'shared product code' }
    It "blocks another customer"      { Check 'src/Projects/Globex/Rules.cs' $PJ | Should -Match 'different customer' }
    It 'blocks shared build files'    { Check 'Directory.Build.props' $PJ | Should -Match 'shared file' }
}

Describe 'Always / never' {
    It 'blocks workflow rule files'   { Check '.claude/settings.json' $P | Should -Match 'workflow rules' }
    It 'blocks nested CLAUDE.md'      { Check 'src/Product/CLAUDE.md' $P | Should -Match 'workflow rules' }
    It 'allows release notes anywhere' { Check 'docs/release-notes/2026.12.md' 'main' | Should -BeNullOrEmpty }
    It 'allows the PR draft file'     { Check '.pr-body.md' $PJ | Should -BeNullOrEmpty }
    It 'ignores files outside the repo' {
        $outside = [IO.Path]::Combine([IO.Path]::GetTempPath(), 'scratch.txt')
        $rel = ConvertTo-RepoRelativePath -Path $outside -RepoRoot $root
        Check $rel 'main' | Should -BeNullOrEmpty
    }
    It 'converts Windows paths' {
        ConvertTo-RepoRelativePath -Path 'C:\repo\src\Product\A.cs' -RepoRoot 'c:\repo' | Should -Be 'src/Product/A.cs'
    }
}

# ---------------------------------------------------------------------------------------------------------------
# Database rules (v3)
# ---------------------------------------------------------------------------------------------------------------
Describe 'Database guard: shell commands' {
    BeforeAll {
        $script:dbc = [pscustomobject]@{ dbTestDatabasePattern = '_Tests$' }
        function Test-DbCmd([string] $Cmd) { Test-DbCommand -Command $Cmd -Config $dbc }
    }
    It 'ignores commands without sqlcmd'           { Test-DbCmd 'git status' | Should -BeNullOrEmpty }
    It 'allows a read-only query on a shared DB'   { Test-DbCmd 'sqlcmd -S srv -C -I -d AD_V3 -Q "SELECT name FROM sys.objects WHERE name LIKE ''%Updated%''"' | Should -BeNullOrEmpty }
    It 'allows sp_helptext on a shared DB'         { Test-DbCmd 'sqlcmd -d AD_V3 -Q "EXEC sp_helptext ''dbo.P1''"' | Should -BeNullOrEmpty }
    It 'allows OBJECT_DEFINITION export'           { Test-DbCmd 'sqlcmd -d AD_V3 -y 0 -Q "SELECT OBJECT_DEFINITION(OBJECT_ID(''dbo.P1''))"' | Should -BeNullOrEmpty }
    It 'blocks UPDATE on a shared DB'              { Test-DbCmd 'sqlcmd -d AD_V3 -Q "UPDATE Common_Master_Rule SET DefaultValue = 1"' | Should -Match 'AD_V3' }
    It 'blocks EXEC of a procedure on a shared DB' { Test-DbCmd 'sqlcmd -d AD_V3 -Q "EXEC dbo.ASRS_HA_Sweep"' | Should -Match 'read-only' }
    It 'blocks a script file on a shared DB'       { Test-DbCmd 'sqlcmd -S srv -d AD_V3 -C -I -i database/WMS-1_P1.sql' | Should -Match 'script file' }
    It 'blocks USE of a shared DB inside the query' { Test-DbCmd 'sqlcmd -d AD_V3_Tests -Q "USE AD_V3; DELETE FROM T"' | Should -Match 'AD_V3' }
    It 'blocks a write that names no database'     { Test-DbCmd 'sqlcmd -S srv -Q "DROP TABLE T"' | Should -Match 'names no database' }
    It 'allows a script file on a test DB'         { Test-DbCmd 'sqlcmd -S srv -d AD_V3_Tests -C -I -i database/WMS-1_P1.sql' | Should -BeNullOrEmpty }
    It 'allows -dName without a space'             { Test-DbCmd 'sqlcmd -dAD_V3_Tests -Q "EXEC dbo.P1"' | Should -BeNullOrEmpty }
    It 'treats -I (quoted identifiers) as no file' { Test-DbCmd 'sqlcmd -d AD_V3 -C -I -Q "SELECT 1"' | Should -BeNullOrEmpty }
    It 'allows RESTORE of a test DB via master'    { Test-DbCmd 'sqlcmd -d master -Q "RESTORE DATABASE [AD_V3_Tests] FROM DISK=''x.bak'' WITH REPLACE"' | Should -BeNullOrEmpty }
    It 'blocks RESTORE of a shared DB'             { Test-DbCmd 'sqlcmd -d master -Q "RESTORE DATABASE AD_V3 FROM DISK=''x.bak''"' | Should -Match 'AD_V3' }
    It 'blocks BACKUP of a shared DB'              { Test-DbCmd 'sqlcmd -d master -Q "BACKUP DATABASE AD_V3 TO DISK=''x.bak''"' | Should -Match 'AD_V3' }
    It 'handles Invoke-Sqlcmd -Database'           { Test-DbCmd 'Invoke-Sqlcmd -ServerInstance s -Database AD_V3 -Query "DELETE FROM T"' | Should -Match 'AD_V3' }
    It 'allows Invoke-Sqlcmd writes on a test DB'  { Test-DbCmd 'Invoke-Sqlcmd -ServerInstance s -Database AD_V3_Tests -InputFile x.sql' | Should -BeNullOrEmpty }
    It 'blocks a sqlcmd -P password'               { Test-DbCmd 'sqlcmd -S s -U u -P Secret1 -d AD_V3 -Q "SELECT 1"' | Should -Match 'password' }
    It 'blocks a Password= connection string'      { Test-DbCmd 'Invoke-Sqlcmd -ConnectionString "Server=s;Database=AD_V3;User Id=u;Password=Secret1" -Query "SELECT 1"' | Should -Match 'password' }
    It 'allows the password from the environment'  { Test-DbCmd '$env:SQLCMDPASSWORD = $pw; sqlcmd -S s -U u -d AD_V3 -Q "SELECT 1"' | Should -BeNullOrEmpty }
    It 'uses the default pattern without config'   { Test-DbCommand -Command 'sqlcmd -d X_Tests -Q "DELETE FROM T"' -Config $null | Should -BeNullOrEmpty }
}

Describe 'Database guard: secrets in files' {
    It 'finds a SQLCMDPASSWORD value'  { Test-TextHasSecret '$env:SQLCMDPASSWORD = ''Example1''' | Should -Match 'SQLCMDPASSWORD' }
    It 'finds Password= in a connection string' { Test-TextHasSecret '"Server=s;Password=abc123;"' | Should -Match 'Password' }
    It 'finds sqlcmd -P'               { Test-TextHasSecret 'sqlcmd -S s -U u -P abc123 -Q "SELECT 1"' | Should -Match '-P' }
    It 'allows placeholders and variables' {
        Test-TextHasSecret "`$env:SQLCMDPASSWORD = '<password>'`nPassword=`$(pw);`nsqlcmd -P `$pw" | Should -BeNullOrEmpty
    }
    It 'allows normal SQL text'        { Test-TextHasSecret 'SELECT PasswordHash FROM Users WHERE Pwd IS NULL' | Should -BeNullOrEmpty }
}

Describe 'Database scripts in a pull request' {
    BeforeAll {
        $script:dbRoot = Join-Path ([IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString())
        New-Item -ItemType Directory -Force -Path (Join-Path $dbRoot 'database'), (Join-Path $dbRoot 'src/Projects/Acme/database') | Out-Null
        foreach ($f in 'database/WMS-1_P1.sql', 'database/WMS-1_P1_rollback.sql', 'database/WMS-1_P2.sql',
                       'database/WMS-1_Rules_SiteValues.sql', 'database/WMS-1_P3_rollback.sql', 'src/Projects/Acme/database/WMS-2_P9.sql') {
            Set-Content -Path (Join-Path $dbRoot $f) -Value '-- test'
        }
        $script:dbCfg = [pscustomobject]@{ dbFolder = 'database/' }
        $script:plan  = 'database/WMS-1_P1.sql | database/WMS-1_P1_rollback.sql | WMS-1_P2.sql | WMS-1_Rules_SiteValues.sql | WMS-1_P3_rollback.sql'
        function Test-DbScripts([string[]] $Files, [string] $Plan = $plan) { Get-DbScriptProblem -ChangedFiles $Files -Config $dbCfg -PlanText $Plan -RepoRoot $dbRoot }
    }
    AfterAll { Remove-Item -Recurse -Force $dbRoot -ErrorAction SilentlyContinue }

    It 'passes a script with its rollback, both in the plan' { Test-DbScripts @('database/WMS-1_P1.sql', 'database/WMS-1_P1_rollback.sql') | Should -BeNullOrEmpty }
    It 'fails a script without a rollback' {
        $r = Test-DbScripts @('database/WMS-1_P2.sql'); $r.Count | Should -Be 1; $r[0].Level | Should -Be 'Error'; $r[0].Message | Should -Match 'no rollback'
    }
    It 'does not need a rollback for site values' { Test-DbScripts @('database/WMS-1_Rules_SiteValues.sql') | Should -BeNullOrEmpty }
    It 'fails a script not in the plan' {
        (Test-DbScripts @('database/WMS-1_P1.sql', 'database/WMS-1_P1_rollback.sql') 'nothing here')[0].Message | Should -Match 'not listed in the plan'
    }
    It 'warns about a rollback changed alone' {
        $r = Test-DbScripts @('database/WMS-1_P3_rollback.sql'); $r[0].Level | Should -Be 'Warning'
    }
    It 'checks database folders inside customer projects' {
        (Test-DbScripts @('src/Projects/Acme/database/WMS-2_P9.sql') 'WMS-2_P9.sql')[0].Message | Should -Match 'no rollback'
    }
    It 'skips deleted scripts and non-SQL files' { Test-DbScripts @('database/Gone.sql', 'database/readme.md', 'src/Product/A.cs') | Should -BeNullOrEmpty }
}
