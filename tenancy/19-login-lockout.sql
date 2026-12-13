/*
    Sign-in lockout: remember failed attempts so a password cannot be guessed at will.

    ---------------------------------------------------------------- the problem

    Nothing recorded a failed sign-in. The login endpoint could be asked for passwords as
    fast as the network allowed, forever, and the only trace was a log line that nothing
    acted on.

    ---------------------------------------------------------------- what this adds

    Three columns on dbo.users, all per login (so a lock in one clinic never touches the
    same username in another -- users are tenant-scoped):

      failed_login_count     INT NOT NULL DEFAULT 0   -- failures inside the current window
      last_failed_login_utc  DATETIME2(7) NULL        -- when the latest failure happened
      lockout_end_utc        DATETIME2(7) NULL        -- sign-in refused until this moment

    The thresholds (attempts, window, lock length) live in the API, not here, so they can
    be tuned without a migration. NULL in the two timestamps means "never failed" and
    "not locked", which is what every existing row gets.

    Additive only: existing rows keep working untouched, and an older API build that does
    not know the columns is unaffected (the count has a default, the others are nullable).

    Idempotent. Safe to re-run: each column is added only if absent.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET QUOTED_IDENTIFIER ON;
GO

---------------------------------------------------------------- guard
IF OBJECT_ID('dbo.users', 'U') IS NULL
BEGIN
    -- Refuse rather than corrupt: there is nothing to add the columns to.
    THROW 51019, 'dbo.users does not exist. Build the schema first (baseline or the tenancy migrations).', 1;
END
GO

---------------------------------------------------------------- 1. the columns
IF COL_LENGTH('dbo.users', 'failed_login_count') IS NULL
BEGIN
    -- Named default so the constraint has the same name in every database.
    ALTER TABLE dbo.users ADD failed_login_count INT NOT NULL
        CONSTRAINT DF_users_failed_login_count DEFAULT (0);
    PRINT '  users.failed_login_count added';
END
ELSE
    PRINT '  users.failed_login_count already present';
GO

IF COL_LENGTH('dbo.users', 'last_failed_login_utc') IS NULL
BEGIN
    ALTER TABLE dbo.users ADD last_failed_login_utc DATETIME2(7) NULL;
    PRINT '  users.last_failed_login_utc added';
END
ELSE
    PRINT '  users.last_failed_login_utc already present';
GO

IF COL_LENGTH('dbo.users', 'lockout_end_utc') IS NULL
BEGIN
    ALTER TABLE dbo.users ADD lockout_end_utc DATETIME2(7) NULL;
    PRINT '  users.lockout_end_utc added';
END
ELSE
    PRINT '  users.lockout_end_utc already present';
GO

---------------------------------------------------------------- report
SELECT 'users with a failure recorded: ' + CAST(COUNT(*) AS VARCHAR)
     + ', currently locked: '
     + CAST(SUM(CASE WHEN lockout_end_utc > SYSUTCDATETIME() THEN 1 ELSE 0 END) AS VARCHAR)
  FROM dbo.users
 WHERE failed_login_count > 0 OR lockout_end_utc IS NOT NULL;
GO
