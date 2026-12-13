<#
.SYNOPSIS
    Brings a database up to the schema in this repository.

.DESCRIPTION
    Applies every script in deploy/manifest.txt, in order, skipping any already applied,
    and records what it ran in dbo.schema_versions.

    Written because the scripts were applied by hand. That was workable against one
    database on one laptop and stops being workable at three environments: the same
    scripts, in the right order, three times, with nothing recording what had already
    run. Drift between QA and UAT would not have been a risk but a certainty, and schema
    drift is a miserable thing to diagnose from a failing test.

    The scripts are all written to be idempotent, so re-running one is safe. The version
    table is not there to make them safe -- it is there so an environment can say what it
    is running, and so a deployment does not take longer every time.

.NOTES
    Needs PowerShell 7 (pwsh), not Windows PowerShell 5.1: the manifest check uses
    Resolve-Path -RelativeBasePath, which arrived in 7.3. The workflow runs it with
    `shell: pwsh` for that reason.

    Note that Export-BaselineSchema.ps1, next door, is the exact opposite -- it drives
    SMO, which does not load in PowerShell 7, so it has to be run with powershell.exe.
    Two scripts in one folder needing two different shells is a good way to lose half an
    hour, so each now says which.

.PARAMETER ValidateOnly
    Checks that every script which changes a database is registered in the manifest, and
    that the manifest names nothing missing, then stops. Touches no database and needs no
    credentials, so a pull request can be checked before there is anywhere to deploy it to.

.PARAMETER Baseline
    Records every script as applied WITHOUT running any of them. For adopting a database
    that already has the schema -- this laptop's, for one. Never use it on a database that
    has not actually had the scripts applied.

.EXAMPLE
    ./Apply-Database.ps1 -ValidateOnly
    ./Apply-Database.ps1 -Server . -Database AyurvedicClinicMgmt -User user1 -Password xxx -DryRun
    ./Apply-Database.ps1 -Server . -Database AyurvedicClinicMgmt -Integrated -Baseline
    ./Apply-Database.ps1 -Server sql-clinic-nonprod.database.windows.net -Database sqldb-clinic-dev -User x -Password y
#>
[CmdletBinding()]
param(
    [string] $Server,
    [string] $Database,
    [string] $User,
    [string] $Password,
    [switch] $Integrated,
    [switch] $DryRun,
    [switch] $Baseline,
    [switch] $ValidateOnly
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$manifestPath = Join-Path $PSScriptRoot 'manifest.txt'

if (-not $ValidateOnly) {
    if (-not $Server -or -not $Database) {
        throw "Give -Server and -Database, or -ValidateOnly to just check the manifest."
    }
    if (-not $Integrated -and (-not $User -or -not $Password)) {
        throw "Give either -Integrated, or both -User and -Password."
    }
}

# sqlcmd rather than a SQL client library: it is already on any machine with SQL tooling,
# it is on the Microsoft-hosted build agents, and it understands GO -- which matters,
# because these scripts use batch separators and splitting on them by hand is a known
# way to break DDL that must stand alone in its own batch.
$sqlcmd = (Get-Command sqlcmd -ErrorAction SilentlyContinue).Source
if (-not $sqlcmd -and -not $ValidateOnly) { throw "sqlcmd is not on PATH. Install the SQL Server command line tools." }

# The password goes in SQLCMDPASSWORD rather than after -P, for two separate reasons.
#
# sqlcmd reads the argument after -P as a flag when it starts with a dash, and the dev
# password does. The whole run died on "Sqlcmd: '-P': Missing argument" -- which names the
# wrong thing, says nothing about the password, and is a miserable half hour for anybody
# who has not seen it before. An environment variable has no such parsing.
#
# And an argument is visible to anyone who can list processes on the machine, including
# on a build agent. A variable set on this process is not.
$auth = @('-E')
if (-not $Integrated) {
    $env:SQLCMDPASSWORD = $Password
    $auth = @('-U', $User)
}
# -b so a failing script fails this script. Without it sqlcmd reports the error and
# exits zero, and a broken deployment looks like a successful one.
$common = @('-S', $Server, '-d', $Database, '-C', '-b') + $auth

function Invoke-Sql {
    param([string] $Query, [switch] $NoHeaders)
    $args = $common + @('-Q', $Query)
    if ($NoHeaders) { $args += @('-h', '-1', '-W') }
    $out = & $sqlcmd @args 2>&1
    if ($LASTEXITCODE -ne 0) { throw ($out | Out-String) }
    return $out
}

function Invoke-SqlFile {
    param([string] $Path)
    # -i, not -Q with the file contents: sqlcmd handles the file's own batching and
    # encoding, and error line numbers then point at the real file.
    $out = & $sqlcmd @($common + @('-i', $Path)) 2>&1
    if ($LASTEXITCODE -ne 0) { throw ($out | Out-String) }
    return $out
}

function Get-Checksum {
    param([string] $Path)
    (Get-FileHash -Path $Path -Algorithm SHA256).Hash
}

Write-Host ""
if ($ValidateOnly) {
    Write-Host "  checking deploy/manifest.txt" -ForegroundColor Cyan
} else {
    Write-Host "  $Database on $Server" -ForegroundColor Cyan
}
Write-Host ""

# ------------------------------------------------------------------ the manifest
if (-not (Test-Path $manifestPath)) { throw "No manifest at $manifestPath" }

$planned = Get-Content $manifestPath |
    ForEach-Object { $_.Trim() } |
    Where-Object { $_ -and -not $_.StartsWith('#') }

# Anything that changes a database and is not in the manifest is a script somebody will
# forget to run. Table definitions are the .sqlproj's business, and these two are tools
# rather than migrations.
# baseline-schema.sql builds the tables an empty database has to have before any of
# these migrations can reshape them. It runs once, by hand, ahead of this script - so it
# is a tool in the same sense restore.sql is, not a step in the ordered sequence.
# schema-fingerprint.sql only reads sys.* and returns rows. It changes nothing, so it is
# a tool as well -- see its header, and deploy/README.md on comparing two databases.
$notMigrations = @('restore.sql', 'baseline-schema.sql', 'baseline-shared-data.sql',
                   'schema-fingerprint.sql')
$onDisk = Get-ChildItem -Path $root -Filter *.sql -Recurse |
    Where-Object {
        # Either separator: the same check has to hold on a Linux build agent, where
        # these paths arrive with forward slashes and a backslash matches nothing.
        # one-off/ holds scripts written for the data in one specific database -- an id
        # remap, a backfill -- run by hand, once, against that database only. They are
        # not migrations: they must never be replayed everywhere, so they are not in the
        # manifest, and the unregistered-script check must not demand that they are.
        $_.FullName -notmatch '[\\/](bin|obj|dbo|test-environment|one-off)[\\/]' -and
        $notMigrations -notcontains $_.Name
    } |
    ForEach-Object { (Resolve-Path -Relative -Path $_.FullName -RelativeBasePath $root) -replace '^\.[\\/]','' -replace '\\','/' }

$unregistered = $onDisk | Where-Object { $planned -notcontains $_ }
if ($unregistered) {
    Write-Host "  These scripts are not in the manifest:" -ForegroundColor Red
    $unregistered | ForEach-Object { Write-Host "     $_" -ForegroundColor Red }
    Write-Host ""
    throw "Every script that changes a database must be in deploy/manifest.txt, in the order it runs."
}

$missing = $planned | Where-Object { -not (Test-Path (Join-Path $root $_)) }
if ($missing) { throw "The manifest names scripts that do not exist: $($missing -join ', ')" }

if ($ValidateOnly) {
    Write-Host "  $($planned.Count) scripts registered, all present." -ForegroundColor Green
    Write-Host ""
    exit 0
}

# ------------------------------------------------------------------ waking the database
# The non-production databases are Azure SQL serverless and pause after an hour idle. The
# first connection then fails or hangs for 30-90s while it resumes, which looks exactly
# like a broken deployment to anybody who has not met it before -- and in CI it simply
# fails the job. Bootstrap-AzureDatabase.ps1 has always retried through this; this script
# did not, which is an odd division given this is the one that runs often.
#
# A login failure is NOT retried. It is not transient, it will never become true by
# waiting, and hammering an authentication endpoint with a password already known to be
# wrong is both pointless and the sort of thing that locks an account.
function Wait-ForDatabase {
    param([int] $TimeoutSeconds = 180)

    $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
    $attempt = 0
    $announced = $false

    while ($true) {
        $attempt++
        $out = & $sqlcmd @($common + @('-l', '30', '-Q', 'SET NOCOUNT ON; SELECT 1')) 2>&1
        if ($LASTEXITCODE -eq 0) {
            if ($announced) { Write-Host "  awake after $attempt attempt(s)." -ForegroundColor Green; Write-Host "" }
            return
        }

        $text = $out | Out-String

        if ($text -match 'Login failed|password|not associated with a trusted') {
            throw "Could not sign in to $Database on $Server.`n$text"
        }

        if ((Get-Date) -ge $deadline) {
            throw "Gave up waiting for $Database on $Server after ${TimeoutSeconds}s.`n$text"
        }

        if (-not $announced) {
            Write-Host "  database is asleep -- waiting for it to resume" -ForegroundColor Yellow
            $announced = $true
        }
        Start-Sleep -Seconds 10
    }
}

Wait-ForDatabase

# ------------------------------------------------------------------ the ledger
Invoke-Sql -Query @"
IF OBJECT_ID('dbo.schema_versions', 'U') IS NULL
BEGIN
    CREATE TABLE dbo.schema_versions (
        script_name  NVARCHAR(260) NOT NULL CONSTRAINT PK_schema_versions PRIMARY KEY,
        checksum     CHAR(64)      NOT NULL,
        applied_at   DATETIME2     NOT NULL CONSTRAINT DF_schema_versions_at DEFAULT (SYSUTCDATETIME()),
        applied_by   NVARCHAR(128) NOT NULL CONSTRAINT DF_schema_versions_by DEFAULT (SUSER_SNAME()),
        duration_ms  INT           NULL
    );
END
"@ | Out-Null

$appliedRows = Invoke-Sql -NoHeaders -Query `
    "SET NOCOUNT ON; SELECT script_name + '|' + checksum FROM dbo.schema_versions;"

$applied = @{}
foreach ($row in $appliedRows) {
    $line = "$row".Trim()
    if ($line -and $line.Contains('|')) {
        $parts = $line.Split('|', 2)
        $applied[$parts[0].Trim()] = $parts[1].Trim()
    }
}

# ------------------------------------------------------------------ what needs doing
$todo = @()
$drifted = @()

foreach ($script in $planned) {
    $full = Join-Path $root $script
    $hash = Get-Checksum $full

    if ($applied.ContainsKey($script)) {
        # A script that changed after it was applied is worth saying out loud. It is not
        # necessarily wrong -- a fixed typo in a comment is harmless -- but it means this
        # database did not necessarily get what the file now says.
        if ($applied[$script] -ne $hash) { $drifted += $script }
        continue
    }
    $todo += [pscustomobject]@{ Script = $script; Path = $full; Checksum = $hash }
}

foreach ($d in $drifted) {
    Write-Host "  changed since it was applied: $d" -ForegroundColor Yellow
}
if ($drifted) { Write-Host "" }

if (-not $todo) {
    Write-Host "  Already up to date -- $($applied.Count) scripts applied." -ForegroundColor Green
    Write-Host ""
    exit 0
}

Write-Host "  $($todo.Count) to apply:" -ForegroundColor Cyan
$todo | ForEach-Object { Write-Host "     $($_.Script)" }
Write-Host ""

if ($DryRun) {
    Write-Host "  Dry run -- nothing was changed." -ForegroundColor Yellow
    Write-Host ""
    exit 0
}

# ------------------------------------------------------------------ apply
$failed = $null

foreach ($item in $todo) {
    $label = $item.Script.PadRight(46)

    if ($Baseline) {
        Write-Host "  recorded  $label" -ForegroundColor DarkGray
        $ms = 0
    }
    else {
        Write-Host -NoNewline "  applying  $label"
        $watch = [System.Diagnostics.Stopwatch]::StartNew()
        try {
            Invoke-SqlFile -Path $item.Path | Out-Null
            $watch.Stop()
            $ms = [int]$watch.ElapsedMilliseconds
            Write-Host " ok  ${ms}ms" -ForegroundColor Green
        }
        catch {
            $watch.Stop()
            Write-Host " FAILED" -ForegroundColor Red
            Write-Host ""
            Write-Host ($_.Exception.Message) -ForegroundColor Red
            $failed = $item.Script
            break
        }
    }

    # Recorded only after it succeeded. A script that failed halfway must be able to run
    # again -- recording it first would hide the failure from the next deployment.
    $name = $item.Script.Replace("'", "''")
    Invoke-Sql -Query @"
INSERT INTO dbo.schema_versions (script_name, checksum, duration_ms)
VALUES ('$name', '$($item.Checksum)', $ms);
"@ | Out-Null
}

Write-Host ""

if ($failed) {
    Write-Host "  Stopped at $failed. Nothing after it was attempted." -ForegroundColor Red
    Write-Host "  Fix it and run again -- everything before it stays applied." -ForegroundColor Red
    Write-Host ""
    exit 1
}

if ($Baseline) {
    Write-Host "  Baselined: $($todo.Count) scripts recorded as applied, none run." -ForegroundColor Green
} else {
    Write-Host "  Done: $($todo.Count) applied." -ForegroundColor Green
}
Write-Host ""
