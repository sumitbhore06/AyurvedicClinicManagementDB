/*
    Sign-in lockout columns, and sign-in sessions on refresh tokens.

    ---------------------------------------------------------------- the problem

    1. The API has mapped three lockout columns on dbo.users since the sign-in lockout
       (API #97): failed_login_count, last_failed_login_utc and lockout_end_utc. Its comment
       names "tenancy/19-login-lockout.sql", but that migration was never added (19 is
       appointment-checked-in-at), so on a database built from these scripts every query
       on users, sign-in included, fails with "Invalid column name".

    2. A refresh token was a loose row: nothing tied it to the sign-in it came from. So a
       used token could not be retired as part of a chain (API #98), sign-out could revoke
       only the one token it was given (#99), and an access token could not be checked
       against its sign-in on each request (#100, #102).

    ---------------------------------------------------------------- what this changes

      dbo.users            adds  failed_login_count     int NOT NULL DEFAULT 0
                           adds  last_failed_login_utc  datetime2 NULL
                           adds  lockout_end_utc        datetime2 NULL
      dbo.refresh_tokens   adds  session_id             uniqueidentifier NULL
                                 (one sign-in: every token a refresh hands on keeps it)
                           adds  revoked_at             datetime2 NULL
                           adds  IX_refresh_tokens_session (tenant_id, session_id)

    ---------------------------------------------------------------- backfill

    None. Existing logins start with no failures and no lock. Existing refresh tokens keep
    session_id NULL; the next refresh starts a session for them.

    Idempotent. Safe to re-run.
*/
SET NOCOUNT ON;

IF COL_LENGTH('dbo.users', 'failed_login_count') IS NULL
    ALTER TABLE dbo.users ADD failed_login_count int NOT NULL
        CONSTRAINT DF_users_failed_login_count DEFAULT (0);

IF COL_LENGTH('dbo.users', 'last_failed_login_utc') IS NULL
    ALTER TABLE dbo.users ADD last_failed_login_utc datetime2(7) NULL;

IF COL_LENGTH('dbo.users', 'lockout_end_utc') IS NULL
    ALTER TABLE dbo.users ADD lockout_end_utc datetime2(7) NULL;

IF COL_LENGTH('dbo.refresh_tokens', 'session_id') IS NULL
    ALTER TABLE dbo.refresh_tokens ADD session_id uniqueidentifier NULL;

IF COL_LENGTH('dbo.refresh_tokens', 'revoked_at') IS NULL
    ALTER TABLE dbo.refresh_tokens ADD revoked_at datetime2(7) NULL;
GO

-- Every authenticated request asks whether its session still has a live token.
IF NOT EXISTS (SELECT 1 FROM sys.indexes
               WHERE object_id = OBJECT_ID(N'dbo.refresh_tokens') AND name = N'IX_refresh_tokens_session')
    CREATE NONCLUSTERED INDEX IX_refresh_tokens_session
        ON dbo.refresh_tokens (tenant_id, session_id)
        INCLUDE (is_revoked, expires_at, user_id)
        WHERE session_id IS NOT NULL;
GO

PRINT '22-auth-sessions: lockout columns and refresh-token sessions in place.';
