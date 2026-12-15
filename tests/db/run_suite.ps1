<#
  Blinkit WCS DB test suite runner.

  What it does
    1. Refreshes the test DB from the source DB (COPY_ONLY backup + restore)      - skip with -NoRefresh
    2. Runs the change files given with -WithFile on the test DB (in that order)
    3. Loads the test data (_common\00_TestData.sql) and takes a database snapshot (clean state)
    4. Runs the tests of suite_list.txt (filtered by -Tier / -Area / -Only); after a REAL test the DB is reverted
       to the snapshot, so every test starts from the same clean state
    5. Writes results\<date_time>\ : one output file per test + summary.txt; exit code 0 = all passed, 1 = not

  Examples (run from any folder; PowerShell 5.1+)
    .\run_suite.ps1 -Tier smoke
    .\run_suite.ps1 -Tier full -WithFile ..\SQL\V3\My_Change.sql
    .\run_suite.ps1 -Only ha_repl\hat_wave_close.sql -NoRefresh
    .\run_suite.ps1 -Area dms_repl

  Password: taken from $env:SQLCMDPASSWORD, else asked once. Never written to any file.
  Only a database whose name ends in _Tests is ever changed; the source DB is only backed up (COPY_ONLY).
#>
[CmdletBinding()]
param(
    [ValidateSet('smoke', 'full', 'manual')] [string] $Tier = 'full',
    [string]   $Area,
    [string[]] $Only,
    [string[]] $WithFile,
    [switch]   $NoRefresh,
    [switch]   $Reseed,                          # with -NoRefresh: reload _common\0*.sql and take a new snapshot (no restore)
    [string]   $Server    = '10.10.12.236,1437',
    [string]   $Login     = 'ASRS',
    [string]   $SourceDb  = 'AD_A1636_ASRS_Dev_V3',
    [string]   $TestDb    = 'AD_A1636_ASRS_Dev_V3_Tests',
    [string]   $BackupDir = 'F:\SQL2025_ASRS\Backup',
    [int]      $TestTimeoutSec = 1800,
    [int]      $KeepResults = 20                 # result folders kept; older ones are deleted at the end of a run
)
$ErrorActionPreference = 'Stop'
$Root = $PSScriptRoot
# -WithFile paths are relative to the folder the runner was called from (e.g. the repo root), not to this folder.
$WithFile = @($WithFile | Where-Object { $_ } | ForEach-Object { (Resolve-Path -LiteralPath $_).Path })
Set-Location $Root                                  # tests use ":r _common\..." relative to this folder

if ($TestDb -notlike '*_Tests') { throw "TestDb must end in _Tests (got $TestDb)." }
if ($TestDb -eq $SourceDb)      { throw 'TestDb and SourceDb are the same.' }
$Snap = "${TestDb}_Snap"

if (-not $env:SQLCMDPASSWORD) {
    $sec = Read-Host "Password for $Login on $Server" -AsSecureString
    $env:SQLCMDPASSWORD = [Runtime.InteropServices.Marshal]::PtrToStringAuto([Runtime.InteropServices.Marshal]::SecureStringToBSTR($sec))
}

function Invoke-Sql([string] $Db, [string] $Query, [int] $Timeout = 600) {
    $ErrorActionPreference = 'Continue'                # sqlcmd messages on stderr must not stop the script
    $out = & sqlcmd -S $Server -U $Login -C -I -b -l 30 -t $Timeout -d $Db -h -1 -Q "SET NOCOUNT ON; $Query" 2>&1 | ForEach-Object { "$_".Trim() }
    if ($LASTEXITCODE -ne 0) { throw "SQL failed on ${Db}: $($out -join ' ')" }
    return $out
}
function Invoke-SqlFile([string] $Db, [string] $File, [string] $OutFile, [int] $Timeout = $TestTimeoutSec) {
    $ErrorActionPreference = 'Continue'
    & sqlcmd -S $Server -U $Login -C -I -l 30 -t $Timeout -d $Db -f 65001 -i $File -o $OutFile 2>&1 | Out-Null
    return $LASTEXITCODE
}
function Reset-ToSnapshot {
    Invoke-Sql 'master' "ALTER DATABASE [$TestDb] SET SINGLE_USER WITH ROLLBACK IMMEDIATE;
        RESTORE DATABASE [$TestDb] FROM DATABASE_SNAPSHOT = '$Snap';
        ALTER DATABASE [$TestDb] SET MULTI_USER;" | Out-Null
}
function Get-Header([string] $File, [string] $Key) {
    $line = Select-String -Path $File -Pattern "^--\s*${Key}\s*:\s*(\S+)" | Select-Object -First 1
    if ($line) { return $line.Matches[0].Groups[1].Value.ToUpper() } else { return '' }
}

$Stamp  = Get-Date -Format 'yyyyMMdd_HHmmss'
$OutDir = Join-Path $Root ("results\" + $Stamp + "_" + ($TestDb -replace '^AD_A1636_ASRS_Dev_', ''))
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
$t0 = Get-Date
Write-Host "Test suite  $Stamp   tier=$Tier  test DB=$TestDb" -ForegroundColor Cyan

# ---- list of tests ----------------------------------------------------------------------------
$tiers = switch ($Tier) { 'smoke' { @('smoke') } 'full' { @('smoke', 'full') } 'manual' { @('manual') } }
$tests = Get-Content (Join-Path $Root 'suite_list.txt') | Where-Object { $_ -match '^\s*(smoke|full|manual)\s+(\S+)' } | ForEach-Object {
    $null = $_ -match '^\s*(smoke|full|manual)\s+(\S+)'; [pscustomobject]@{ Tier = $Matches[1]; File = $Matches[2] } }
if ($Only) {   # listed files keep their tier; a file not (yet) in suite_list.txt runs as tier adhoc
    $listed = @($tests | ForEach-Object { $_.File })
    $tests = @($tests | Where-Object { $Only -contains $_.File }) + @($Only | Where-Object { $listed -notcontains $_ } | ForEach-Object { [pscustomobject]@{ Tier = 'adhoc'; File = $_ } })
}
else {
    $tests = $tests | Where-Object { $tiers -contains $_.Tier }
    if ($Area) { $tests = $tests | Where-Object { $_.File -like "$Area\*" } }
}
$tests = @($tests)
if ($tests.Count -eq 0) { throw 'No test selected.' }
foreach ($t in $tests) { if (-not (Test-Path (Join-Path $Root $t.File))) { throw "Missing test file $($t.File)" } }

# ---- 1. refresh -------------------------------------------------------------------------------
$snapExists = (Invoke-Sql 'master' "SELECT COUNT(*) FROM sys.databases WHERE name = '$Snap'") -join '' -match '1'
if (-not $NoRefresh) {
    Write-Host "1. Refresh $TestDb from $SourceDb ..."
    if ($snapExists) { Invoke-Sql 'master' "DROP DATABASE [$Snap]" | Out-Null; $snapExists = $false }
    $bak = "$BackupDir\${SourceDb}_SuiteBase.bak"
    Invoke-Sql 'master' "BACKUP DATABASE [$SourceDb] TO DISK = '$bak' WITH COPY_ONLY, INIT, COMPRESSION, CHECKSUM" 1800 | Out-Null
    $files = Invoke-Sql 'master' "SELECT CONCAT(name COLLATE DATABASE_DEFAULT, '|', physical_name COLLATE DATABASE_DEFAULT, '|', type_desc COLLATE DATABASE_DEFAULT) FROM sys.master_files WHERE database_id = DB_ID('$TestDb')"
    $move = ($files | Where-Object { $_ -match '\|' } | ForEach-Object { $p = $_.Split('|'); "MOVE '$($p[0])' TO '$($p[1])'" }) -join ', '
    if (-not $move) { throw "$TestDb not found - create it once by restoring a copy of $SourceDb." }
    Invoke-Sql 'master' "ALTER DATABASE [$TestDb] SET SINGLE_USER WITH ROLLBACK IMMEDIATE;
        RESTORE DATABASE [$TestDb] FROM DISK = '$bak' WITH REPLACE, $move;
        ALTER DATABASE [$TestDb] SET MULTI_USER;" 1800 | Out-Null
}

# ---- 2. change files / 3. fixture + snapshot ---------------------------------------------------
if ($Reseed -and $NoRefresh -and $snapExists) { Write-Host '1. -Reseed: back to the clean snapshot, then reload setup files'; Reset-ToSnapshot }
if (-not $NoRefresh -or -not $snapExists -or $Reseed) {
    $i = 0
    foreach ($f in $WithFile) {
        $i++; $full = $f
        Write-Host "2. Apply change file $full"
        $o = Join-Path $OutDir ("00_change_{0}.txt" -f $i)
        $ErrorActionPreference = 'Continue'
        & sqlcmd -S $Server -U $Login -C -I -b -l 30 -t 1800 -d $TestDb -f 65001 -i $full -o $o 2>&1 | Out-Null
        $ErrorActionPreference = 'Stop'
        if ($LASTEXITCODE -ne 0) { throw "Change file failed: $full (see $o)" }
    }
    Write-Host '3. Load test data + helpers + snapshot'
    foreach ($cf in (Get-ChildItem (Join-Path $Root '_common') -Filter '0*.sql' | Sort-Object Name)) {
        $o = Join-Path $OutDir ("00_{0}.txt" -f $cf.BaseName)
        if ((Invoke-SqlFile $TestDb "_common\$($cf.Name)" $o 600) -ne 0 -or (Select-String -Path $o -Pattern '^Msg \d+, Level (1[1-9]|2\d)' -Quiet)) {
            throw "Setup file $($cf.Name) failed (see $o)" }
    }
    if ($snapExists) { Invoke-Sql 'master' "DROP DATABASE [$Snap]" | Out-Null }
    $dataFile = (Invoke-Sql 'master' "SELECT CONCAT(name COLLATE DATABASE_DEFAULT, '|', physical_name COLLATE DATABASE_DEFAULT) FROM sys.master_files WHERE database_id = DB_ID('$TestDb') AND type = 0") | Where-Object { $_ -match '\|' }
    $onList = ($dataFile | ForEach-Object { $p = $_.Split('|'); $ss = [IO.Path]::ChangeExtension($p[1], $null).TrimEnd('.') + '_Snap.ss'; "(NAME = '$($p[0])', FILENAME = '$ss')" }) -join ', '
    Invoke-Sql 'master' "CREATE DATABASE [$Snap] ON $onList AS SNAPSHOT OF [$TestDb]" | Out-Null
} else {
    Write-Host '1-3. -NoRefresh: reverting to the existing snapshot'
    Reset-ToSnapshot
}

# ---- 4. run the tests --------------------------------------------------------------------------
$rows = @()
foreach ($t in $tests) {
    $file = Join-Path $Root $t.File
    $type = Get-Header $file 'Type'
    $allow = Get-Header $file 'AllowErrors'
    $name = $t.File -replace '[\\/]', '_' -replace '\.sql$', ''
    $out = Join-Path $OutDir "$name.txt"
    $s = Get-Date
    Write-Host ("4. {0,-48} " -f $t.File) -NoNewline
    $null = Invoke-SqlFile $TestDb $file $out
    $ms = [int]((Get-Date) - $s).TotalMilliseconds
    $text = if (Test-Path $out) { Get-Content $out } else { @() }
    $res  = @($text | Where-Object { $_ -like '##RESULT|*' })
    $fail = @($res | Where-Object { $_.Split('|')[2] -ne 'PASS' })
    $errs = @($text | Where-Object { $_ -match '^Msg \d+, Level (1[1-9]|2\d)' })
    $allowN = if ($allow -match '^\d+$') { [int]$allow } else { 0 }
    $status = if (-not ($text -contains '##END')) { 'ABORTED' }
              elseif ($errs.Count -gt $allowN) { 'ERROR' }
              elseif ($res.Count -eq 0) { 'NOCHECKS' }
              elseif ($fail.Count -gt 0) { 'FAIL' } else { 'PASS' }
    $color = if ($status -eq 'PASS') { 'Green' } elseif ($status -eq 'NOCHECKS') { 'Yellow' } else { 'Red' }
    Write-Host ("{0,-8} {1,3} checks {2,3} failed {3,2} errors {4,7} ms" -f $status, $res.Count, $fail.Count, $errs.Count, $ms) -ForegroundColor $color
    $rows += [pscustomobject]@{ Test = $t.File; Tier = $t.Tier; Type = $type; Status = $status; Checks = $res.Count; Failed = $fail.Count;
                                Errors = $errs.Count; Ms = $ms; FailLines = $fail; ErrLines = ($errs | Select-Object -First 3) }
    if ($type -eq 'REAL') { Reset-ToSnapshot }
}

# ---- 5. summary --------------------------------------------------------------------------------
$ok = @($rows | Where-Object Status -eq 'PASS').Count
$sum = @()
$sum += "Test suite run $Stamp   tier=$Tier   test DB=$TestDb   source=$SourceDb   refresh=$(-not $NoRefresh)"
if ($WithFile) { $sum += "Change files: $($WithFile -join ', ')" }
$sum += "Result: $ok of $($rows.Count) tests passed   time $([int]((Get-Date) - $t0).TotalSeconds) s"
$sum += ''
$sum += ($rows | Format-Table Test, Tier, Type, Status, Checks, Failed, Errors, Ms -AutoSize | Out-String -Width 200).TrimEnd()
foreach ($r in ($rows | Where-Object Status -ne 'PASS')) {
    $sum += ''; $sum += "--- $($r.Test): $($r.Status)"
    foreach ($l in $r.FailLines) { $p = $l.Split('|'); $sum += "    FAIL  $($p[1])   expected [$($p[3])]  actual [$($p[4])]  $($p[5])" }
    foreach ($l in $r.ErrLines)  { $sum += "    ERROR $l" }
}
$sum | Set-Content -Path (Join-Path $OutDir 'summary.txt') -Encoding UTF8
Get-ChildItem (Join-Path $Root 'results') -Directory | Sort-Object Name -Descending | Select-Object -Skip $KeepResults | Remove-Item -Recurse -Force
Write-Host ''
Write-Host "Result: $ok of $($rows.Count) tests passed.  Summary: $OutDir\summary.txt" -ForegroundColor $(if ($ok -eq $rows.Count) { 'Green' } else { 'Red' })
if ($ok -eq $rows.Count) { exit 0 } else { exit 1 }
