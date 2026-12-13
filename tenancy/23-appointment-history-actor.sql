/*
    Appointment history records who acted, and every step of an appointment's life.

    ---------------------------------------------------------------- the problem

    appointment_history had no column for the person who acted: only cancelled_by, which is
    the kind of canceller (Admin, Doctor, Patient, System), sent by the browser. Nobody could
    tell who confirmed, rescheduled or cancelled an appointment (API #57). And the history
    was written by the browser after the fact, for cancellations only: booking and check-in
    left nothing (API #38). Its action_type CHECK also had no value for a check-in, for an
    appointment started, or for one set back to Scheduled.

    ---------------------------------------------------------------- what this changes

      adds      performed_by       int NULL            the signed-in user (users.user_id)
      adds      performed_by_name  nvarchar(255) NULL  their name when they acted
      widens    the action_type CHECK with Scheduled, In_progress, Checked_in, Check_in_undone
                (it keeps Created, Confirmed, Rescheduled, Cancelled, Completed, No_show)

    The action_type CHECK was created unnamed, so its name differs per database; it is
    found by its definition, dropped and re-created as CK_appointment_history_action_type.
    CHK_ah_cancel_reason and CHK_ah_reschedule_dates are left as they are.

    ---------------------------------------------------------------- backfill

    None. Existing entries keep performed_by NULL: who acted then was never recorded.

    Idempotent. Safe to re-run.
*/
SET NOCOUNT ON;

IF COL_LENGTH('dbo.appointment_history', 'performed_by') IS NULL
    ALTER TABLE dbo.appointment_history ADD performed_by int NULL;

IF COL_LENGTH('dbo.appointment_history', 'performed_by_name') IS NULL
    ALTER TABLE dbo.appointment_history ADD performed_by_name nvarchar(255) NULL;
GO

IF NOT EXISTS (SELECT 1 FROM sys.check_constraints
               WHERE parent_object_id = OBJECT_ID(N'dbo.appointment_history')
                 AND name = N'CK_appointment_history_action_type')
BEGIN
    BEGIN TRANSACTION;

    DECLARE @old sysname, @sql nvarchar(400);
    DECLARE old_checks CURSOR LOCAL FAST_FORWARD FOR
        SELECT name FROM sys.check_constraints
        WHERE parent_object_id = OBJECT_ID(N'dbo.appointment_history')
          AND definition LIKE N'%\[action_type\]=%' ESCAPE N'\'
          AND name NOT IN (N'CHK_ah_cancel_reason', N'CHK_ah_reschedule_dates');
    OPEN old_checks;
    FETCH NEXT FROM old_checks INTO @old;
    WHILE @@FETCH_STATUS = 0
    BEGIN
        SET @sql = N'ALTER TABLE dbo.appointment_history DROP CONSTRAINT ' + QUOTENAME(@old) + N';';
        EXEC sp_executesql @sql;
        FETCH NEXT FROM old_checks INTO @old;
    END
    CLOSE old_checks;
    DEALLOCATE old_checks;

    IF EXISTS (SELECT 1 FROM dbo.appointment_history
               WHERE action_type IS NOT NULL
                 AND action_type NOT IN (N'Created', N'Scheduled', N'Confirmed', N'Checked_in', N'Check_in_undone',
                                         N'In_progress', N'Rescheduled', N'Cancelled', N'Completed', N'No_show'))
    BEGIN
        ROLLBACK TRANSACTION;
        THROW 51023, '23-appointment-history-actor: appointment_history holds an action_type outside the allowed set; nothing was changed.', 1;
    END

    ALTER TABLE dbo.appointment_history WITH CHECK ADD CONSTRAINT CK_appointment_history_action_type
        CHECK (action_type IN (N'Created', N'Scheduled', N'Confirmed', N'Checked_in', N'Check_in_undone',
                               N'In_progress', N'Rescheduled', N'Cancelled', N'Completed', N'No_show'));

    COMMIT TRANSACTION;
END
GO

PRINT '23-appointment-history-actor: performed_by columns and the wider action_type check in place.';
