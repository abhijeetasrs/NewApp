# Claude Code PreToolUse hook for database safety (v3).
#   Bash / PowerShell : sqlcmd / Invoke-Sqlcmd may change only databases matching dbTestDatabasePattern
#                       (default '_Tests$'); read-only queries may run anywhere; no passwords on the command line.
#   Edit / Write      : no passwords or connection-string credentials written into files.
# Reads the tool call as JSON on stdin. Exit 0 = allow, exit 2 = block (stderr is shown to Claude).
# Fails closed: if the guard itself errors, the tool call is blocked.
# Rules live in ScopeRules.psm1 (tests: ScopeRules.Tests.ps1).

$ErrorActionPreference = 'Stop'
try {
    $payload  = [Console]::In.ReadToEnd() | ConvertFrom-Json
    $toolName = [string]$payload.tool_name
    $ti       = $payload.tool_input
    $props    = @($ti.PSObject.Properties.Name)

    Import-Module (Join-Path $PSScriptRoot 'ScopeRules.psm1') -Force
    $config = $null
    $repoRoot = $env:CLAUDE_PROJECT_DIR
    if ($repoRoot -and (Test-Path -LiteralPath (Join-Path $repoRoot 'scripts/ai-workflow/workflow.config.json'))) {
        $config = Get-WorkflowConfig -RepoRoot $repoRoot
    }

    if ($toolName -in @('Bash', 'PowerShell')) {
        $command = ''
        if ($props -contains 'command') { $command = [string]$ti.command }
        $reason = Test-DbCommand -Command $command -Config $config
        if ($reason) {
            [Console]::Error.WriteLine("Blocked by database guard: $reason")
            exit 2
        }
        exit 0
    }

    $parts = @()
    foreach ($p in @('content', 'new_string', 'new_source')) {
        if ($props -contains $p) { $parts += [string]$ti.$p }
    }
    if ($props -contains 'edits') {
        foreach ($e in @($ti.edits)) { $parts += [string]$e.new_string }
    }
    $found = Test-TextHasSecret -Text ($parts -join "`n")
    if ($found) {
        [Console]::Error.WriteLine("Blocked by database guard: the new text contains $found. Never write passwords or credentials into files; the developer passes them at run time (environment variable).")
        exit 2
    }
    exit 0
}
catch {
    [Console]::Error.WriteLine("Database guard error (blocked to be safe): $($_.Exception.Message)")
    exit 2
}
