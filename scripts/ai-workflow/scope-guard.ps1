# Claude Code PreToolUse hook (Edit, MultiEdit, Write, NotebookEdit).
# Reads the tool call as JSON on stdin. Exit 0 = allow, exit 2 = block
# (the message on stderr is shown to Claude so it can correct course).
# Fails closed: if the guard itself errors, the edit is blocked.

$ErrorActionPreference = 'Stop'
try {
    $payload = [Console]::In.ReadToEnd() | ConvertFrom-Json
    $toolName = [string]$payload.tool_name
    $ti = $payload.tool_input
    $props = @($ti.PSObject.Properties.Name)

    $file = $null
    foreach ($p in @('file_path', 'notebook_path')) {
        if ($props -contains $p) { $file = [string]$ti.$p; break }
    }
    if (-not $file) { exit 0 }

    $parts = @()
    foreach ($p in @('content', 'new_string', 'new_source')) {
        if ($props -contains $p) { $parts += [string]$ti.$p }
    }
    if ($props -contains 'edits') {
        foreach ($e in @($ti.edits)) { $parts += [string]$e.new_string }
    }
    $newContent = $parts -join "`n"

    $repoRoot = $env:CLAUDE_PROJECT_DIR
    if (-not $repoRoot) { $repoRoot = "$(git rev-parse --show-toplevel)".Trim() }

    Import-Module (Join-Path $PSScriptRoot 'ScopeRules.psm1') -Force
    $config = Get-WorkflowConfig -RepoRoot $repoRoot
    $branch = "$(git -C $repoRoot branch --show-current)".Trim()
    $ctx    = Get-ChangeContext -Branch $branch -Config $config
    $rel    = ConvertTo-RepoRelativePath -Path $file -RepoRoot $repoRoot

    $reason = Test-ChangeScope -RelPath $rel -Context $ctx -Config $config -RepoRoot $repoRoot `
        -ToolName $toolName -NewContent $newContent
    if ($reason) {
        [Console]::Error.WriteLine("Blocked by scope guard: $reason")
        exit 2
    }
    exit 0
}
catch {
    [Console]::Error.WriteLine("Scope guard error (edit blocked to be safe): $($_.Exception.Message)")
    exit 2
}
