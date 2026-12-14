/*
    The audit log can record sign-in and access events, and is indexed for paging.

    ---------------------------------------------------------------- the problem

    1. dbo.audit_log.action_type was restricted by an UNNAMED check to INSERT, UPDATE and
       DELETE. Sign-ins, failed sign-ins, sign-outs, revoked sessions, password changes and
       "someone opened this patient's record" are events a clinic must be able to review,
       and the database rejected every one of them.

    2. The audit screen read the whole log for a tenant and sorted it. With nothing indexed
       on (tenant, time) that is a scan of a table that only grows.

    ---------------------------------------------------------------- what this does

      1. Replaces the unnamed CHECK on action_type with CK_audit_log_action_type allowing
         INSERT, UPDATE, DELETE, LOGIN, LOGIN_FAIL, LOGOUT, REVOKED, PASSWORD, VIEW.
         This only WIDENS the set, so no existing row can fail it. The old constraint is
         found through sys.check_constraints three ways, because its generated name differs
         per database: by the column it guards (parent_column_id), by its definition
         mentioning action_type, and by the name CK_audit_log_action_type itself. Drop and
         add run in ONE batch inside ONE transaction, so a failure never leaves the column
         without a CHECK.
         action_type is NVARCHAR(10); the longest new code, LOGIN_FAIL, is exactly 10, so
         the column needs no change. The script refuses if that stops being true.

      2. IX_audit_log_tenant_changed (tenant_id, changed_at DESC) INCLUDE (table_name,
         action_type, user_id, username, record_id, changed_by, branch_id, ip_address): the
         paged list reads newest first without touching old_values / new_values.

    Idempotent. Safe to re-run.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET QUOTED_IDENTIFIER ON;
GO

---------------------------------------------------------------- guard
IF OBJECT_ID('dbo.audit_log', 'U') IS NULL
BEGIN
    THROW 51022, 'dbo.audit_log does not exist. Build the schema first (baseline or the tenancy migrations).', 1;
END

IF COL_LENGTH('dbo.audit_log', 'action_type') IS NULL
BEGIN
    THROW 51022, 'dbo.audit_log.action_type does not exist, so its constraint cannot be widened.', 1;
END

-- NVARCHAR(10) reports 20 bytes (-1 is MAX). LOGIN_FAIL needs 10 characters.
IF COL_LENGTH('dbo.audit_log', 'action_type') <> -1 AND COL_LENGTH('dbo.audit_log', 'action_type') < 20
BEGIN
    THROW 51022, 'dbo.audit_log.action_type is shorter than 10 characters, so LOGIN_FAIL would not fit.', 1;
END

DECLARE @missingCols NVARCHAR(500) = NULL;
SELECT @missingCols = CONCAT(@missingCols + N', ', c.col)
  FROM (VALUES (N'tenant_id'), (N'changed_at'), (N'table_name'), (N'user_id'), (N'username'),
               (N'record_id'), (N'changed_by'), (N'branch_id'), (N'ip_address')) c(col)
 WHERE COL_LENGTH('dbo.audit_log', c.col) IS NULL;

IF @missingCols IS NOT NULL
BEGIN
    DECLARE @msg NVARCHAR(1000) = N'dbo.audit_log is missing column(s): ' + @missingCols;
    THROW 51022, @msg, 1;
END
GO

---------------------------------------------------------------- 1. the CHECK
-- Drop and add in one batch, one transaction: all or nothing.
BEGIN TRANSACTION;

DECLARE @drop NVARCHAR(MAX) = N'';
SELECT @drop = @drop + N'ALTER TABLE dbo.audit_log DROP CONSTRAINT ' + QUOTENAME(cc.name) + N';' + CHAR(10)
  FROM sys.check_constraints cc
 WHERE cc.parent_object_id = OBJECT_ID('dbo.audit_log')
   AND (   cc.parent_column_id = COLUMNPROPERTY(OBJECT_ID('dbo.audit_log'), 'action_type', 'ColumnId')
        OR cc.definition LIKE N'%action_type%'
        OR cc.name = N'CK_audit_log_action_type');

IF LEN(@drop) > 0
BEGIN
    EXEC sys.sp_executesql @drop;
    PRINT '  existing action_type check dropped';
END

IF NOT EXISTS (SELECT 1 FROM sys.check_constraints
                WHERE parent_object_id = OBJECT_ID('dbo.audit_log')
                  AND name = N'CK_audit_log_action_type')
BEGIN
    EXEC sys.sp_executesql N'ALTER TABLE dbo.audit_log WITH CHECK ADD CONSTRAINT CK_audit_log_action_type CHECK
    (
        action_type IN (N''INSERT'', N''UPDATE'', N''DELETE'', N''LOGIN'', N''LOGIN_FAIL'',
                        N''LOGOUT'', N''REVOKED'', N''PASSWORD'', N''VIEW'')
    );';
    PRINT '  CK_audit_log_action_type now allows LOGIN, LOGIN_FAIL, LOGOUT, REVOKED, PASSWORD, VIEW';
END

COMMIT TRANSACTION;
GO

---------------------------------------------------------------- 2. the index
IF NOT EXISTS (SELECT 1 FROM sys.indexes
                WHERE object_id = OBJECT_ID('dbo.audit_log') AND name = 'IX_audit_log_tenant_changed')
BEGIN
    CREATE NONCLUSTERED INDEX IX_audit_log_tenant_changed
        ON dbo.audit_log (tenant_id, changed_at DESC)
        INCLUDE (table_name, action_type, user_id, username, record_id, changed_by, branch_id, ip_address);
    PRINT '  IX_audit_log_tenant_changed created';
END
ELSE
    PRINT '  IX_audit_log_tenant_changed already present';
GO

---------------------------------------------------------------- report
SELECT 'audit_log rows: ' + CAST(COUNT(*) AS VARCHAR) FROM dbo.audit_log;
GO
