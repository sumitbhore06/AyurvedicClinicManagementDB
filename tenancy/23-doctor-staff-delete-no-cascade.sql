/*
    Deleting a doctor or a staff member must never destroy or blank clinical history.

    ---------------------------------------------------------------- the problem

    Five foreign keys onto dbo.doctors and dbo.staff carry a delete rule that
    rewrites history instead of refusing:

        FK_apt_doctor         appointments.doctor_id           -> doctors   ON DELETE CASCADE
        FK_as_doctor          appointment_slots.doctor_id      -> doctors   ON DELETE CASCADE
        FK_ds_doctor          doctor_schedule.doctor_id        -> doctors   ON DELETE CASCADE
        FK_encounter_staff    patient_encounters.staff_id      -> staff     ON DELETE SET NULL
        FK_inv_report_staff   investigation_reports.reviewed_by-> staff     ON DELETE SET NULL

    Deleting a doctor cascaded through appointments and, from there, through
    appointment_history and appointment_reminders: every appointment the doctor ever
    had, with its audit trail, gone in one statement. Deleting a staff member nulled
    the author of every encounter they saw and the reviewer of every investigation
    report they signed off, so the record kept the clinical content and lost who
    was responsible for it. Neither leaves any trace.

    The API already refuses to delete a doctor or staff member who has history
    (API #84, #91), so NO ACTION is safe to deploy: nothing the API does depends on
    the cascade or the SET NULL. This migration closes the same hole in the database,
    so that a hand-run DELETE or a future endpoint cannot reopen it. Same reasoning
    and same shape as 16-patient-delete-no-cascade.sql.

    ---------------------------------------------------------------- what this does

    1. Drops each of the five and recreates it identically except for the delete rule,
       which becomes NO ACTION: same name, same column, same target, same update rule
       (NO ACTION, as it is now). All five are single-column, as is every other
       foreign key in this schema onto these tables -- none is composite with
       tenant_id, so none is made so here. Each constraint is located by parent
       table, parent column and referenced table, not by name, so a database whose
       constraint carries a different name is still found and keeps its own name.

       WITH CHECK on the recreate, so the constraints come back trusted. (Unlike
       16, which used NOCHECK: these five tables are small, and a trusted
       constraint lets the optimiser use it.) If any row somehow violates the
       relationship the ADD fails and the whole transaction rolls back, leaving
       every constraint as it was.

       All five run in one transaction with XACT_ABORT ON: either every rule is
       tightened or none is.

    2. patient_encounters.appointment_id has never had a foreign key at all, so an
       encounter can point at an appointment that does not exist. This adds
       FK_encounter_appointment -> appointments (appointment_id), NO ACTION, but
       ONLY when no orphans exist (an encounter whose appointment_id is not null
       and matches no appointment). If there are orphans the FK is NOT added and
       the migration does NOT fail: it prints the orphan count and carries on.
       Those rows need a one-off repair against that database's actual data
       (see one-off/README.md) -- deciding whether to null the pointer or restore
       the appointment is a human judgement, not a migration's. Re-running this
       migration after the repair adds the FK.

       The baseline has no index on patient_encounters.appointment_id, so one is
       added first (IX_patient_encounters_appointment), as other foreign keys here
       have, so that the FK check and the lookup of "the encounter for this
       appointment" do not scan the table.

    Idempotent: a constraint already at NO ACTION is left exactly as it is, an
    existing index or FK is not re-added, so re-running does nothing.
*/
SET NOCOUNT ON;
GO

---------------------------------------------------------------- preconditions
-- Refuse rather than guess if the objects this migration works on are not there.
DECLARE @missing nvarchar(400) = NULL;

IF OBJECT_ID('dbo.doctors') IS NULL                    SET @missing = 'dbo.doctors';
ELSE IF OBJECT_ID('dbo.staff') IS NULL                 SET @missing = 'dbo.staff';
ELSE IF OBJECT_ID('dbo.appointments') IS NULL          SET @missing = 'dbo.appointments';
ELSE IF OBJECT_ID('dbo.appointment_slots') IS NULL     SET @missing = 'dbo.appointment_slots';
ELSE IF OBJECT_ID('dbo.doctor_schedule') IS NULL       SET @missing = 'dbo.doctor_schedule';
ELSE IF OBJECT_ID('dbo.patient_encounters') IS NULL    SET @missing = 'dbo.patient_encounters';
ELSE IF OBJECT_ID('dbo.investigation_reports') IS NULL SET @missing = 'dbo.investigation_reports';
ELSE IF COL_LENGTH('dbo.patient_encounters', 'appointment_id') IS NULL
                                                       SET @missing = 'dbo.patient_encounters.appointment_id';
ELSE IF COL_LENGTH('dbo.patient_encounters', 'staff_id') IS NULL
                                                       SET @missing = 'dbo.patient_encounters.staff_id';
ELSE IF COL_LENGTH('dbo.investigation_reports', 'reviewed_by') IS NULL
                                                       SET @missing = 'dbo.investigation_reports.reviewed_by';

IF @missing IS NOT NULL
BEGIN
    DECLARE @pmsg nvarchar(400) = 'Cannot apply 23-doctor-staff-delete-no-cascade: ' + @missing + ' does not exist.';
    THROW 51023, @pmsg, 1;
END
GO

---------------------------------------------------------------- 1. the five delete rules
SET XACT_ABORT ON;
GO

BEGIN TRANSACTION;

DECLARE @fixes TABLE (
    child_table sysname,
    child_col   sysname,
    parent_tbl  sysname,
    parent_col  sysname,
    label       sysname   -- expected name, for messages only; the lookup does not use it
);

INSERT INTO @fixes (child_table, child_col, parent_tbl, parent_col, label)
VALUES ('appointments',          'doctor_id',   'doctors', 'doctor_id', 'FK_apt_doctor'),
       ('appointment_slots',     'doctor_id',   'doctors', 'doctor_id', 'FK_as_doctor'),
       ('doctor_schedule',       'doctor_id',   'doctors', 'doctor_id', 'FK_ds_doctor'),
       ('patient_encounters',    'staff_id',    'staff',   'staff_id',  'FK_encounter_staff'),
       ('investigation_reports', 'reviewed_by', 'staff',   'staff_id',  'FK_inv_report_staff');

DECLARE @child sysname, @col sysname, @ptbl sysname, @pcol sysname, @label sysname,
        @fk sysname, @del tinyint, @upd tinyint, @sql nvarchar(max), @changed INT = 0;

DECLARE fix_cursor CURSOR LOCAL FAST_FORWARD FOR
    SELECT child_table, child_col, parent_tbl, parent_col, label FROM @fixes;

OPEN fix_cursor;
FETCH NEXT FROM fix_cursor INTO @child, @col, @ptbl, @pcol, @label;

WHILE @@FETCH_STATUS = 0
BEGIN
    SET @fk = NULL; SET @del = NULL; SET @upd = NULL;

    -- Find the constraint by what it connects, not by what it is called.
    SELECT @fk = f.name, @del = f.delete_referential_action, @upd = f.update_referential_action
      FROM sys.foreign_keys f
      JOIN sys.foreign_key_columns fc ON fc.constraint_object_id = f.object_id
      JOIN sys.columns pc ON pc.object_id = fc.parent_object_id     AND pc.column_id = fc.parent_column_id
      JOIN sys.columns rc ON rc.object_id = fc.referenced_object_id AND rc.column_id = fc.referenced_column_id
     WHERE f.parent_object_id     = OBJECT_ID('dbo.' + QUOTENAME(@child))
       AND f.referenced_object_id = OBJECT_ID('dbo.' + QUOTENAME(@ptbl))
       AND pc.name = @col
       AND rc.name = @pcol
       AND (SELECT COUNT(*) FROM sys.foreign_key_columns x WHERE x.constraint_object_id = f.object_id) = 1;

    IF @fk IS NULL
        PRINT '  ' + @child + '.' + @col + ': no foreign key to ' + @ptbl + ' found (expected ' + @label + '), skipped';
    ELSE IF @del = 0
        PRINT '  ' + @child + '.' + @fk + ': already NO ACTION';
    ELSE
    BEGIN
        SET @sql = 'ALTER TABLE dbo.' + QUOTENAME(@child)
                 + ' DROP CONSTRAINT ' + QUOTENAME(@fk) + ';';
        EXEC sp_executesql @sql;

        -- update rule preserved as it is now (NO ACTION in this schema)
        SET @sql = 'ALTER TABLE dbo.' + QUOTENAME(@child)
                 + ' WITH CHECK ADD CONSTRAINT ' + QUOTENAME(@fk)
                 + ' FOREIGN KEY (' + QUOTENAME(@col) + ')'
                 + ' REFERENCES dbo.' + QUOTENAME(@ptbl) + ' (' + QUOTENAME(@pcol) + ')'
                 + ' ON DELETE NO ACTION'
                 + CASE @upd WHEN 1 THEN ' ON UPDATE CASCADE'
                             WHEN 2 THEN ' ON UPDATE SET NULL'
                             WHEN 3 THEN ' ON UPDATE SET DEFAULT'
                             ELSE ' ON UPDATE NO ACTION' END
                 + ';';
        EXEC sp_executesql @sql;

        PRINT '  ' + @child + '.' + @fk + ': ON DELETE '
            + CASE @del WHEN 1 THEN 'CASCADE' WHEN 2 THEN 'SET NULL' ELSE 'SET DEFAULT' END
            + ' -> NO ACTION';
        SET @changed = @changed + 1;
    END

    FETCH NEXT FROM fix_cursor INTO @child, @col, @ptbl, @pcol, @label;
END

CLOSE fix_cursor;
DEALLOCATE fix_cursor;

COMMIT TRANSACTION;

PRINT '  delete rules tightened: ' + CAST(@changed AS VARCHAR);
GO

---------------------------------------------------------------- prove it
-- Refuse rather than report success if any of the five still cascades or nulls.
DECLARE @loose INT = (
    SELECT COUNT(*)
      FROM sys.foreign_keys f
      JOIN sys.foreign_key_columns fc ON fc.constraint_object_id = f.object_id
      JOIN sys.columns pc ON pc.object_id = fc.parent_object_id AND pc.column_id = fc.parent_column_id
     WHERE f.delete_referential_action <> 0
       AND ( (f.referenced_object_id = OBJECT_ID('dbo.doctors') AND
              ( (f.parent_object_id = OBJECT_ID('dbo.appointments')      AND pc.name = 'doctor_id')
             OR (f.parent_object_id = OBJECT_ID('dbo.appointment_slots') AND pc.name = 'doctor_id')
             OR (f.parent_object_id = OBJECT_ID('dbo.doctor_schedule')   AND pc.name = 'doctor_id') ))
          OR (f.referenced_object_id = OBJECT_ID('dbo.staff') AND
              ( (f.parent_object_id = OBJECT_ID('dbo.patient_encounters')    AND pc.name = 'staff_id')
             OR (f.parent_object_id = OBJECT_ID('dbo.investigation_reports') AND pc.name = 'reviewed_by') )) )
);

IF @loose > 0
BEGIN
    DECLARE @vmsg nvarchar(400) =
        CAST(@loose AS nvarchar(10))
        + ' foreign key(s) onto dbo.doctors / dbo.staff still cascade or set null on delete.';
    THROW 51023, @vmsg, 1;
END

PRINT '  verified: deleting a doctor or staff member can no longer cascade or null history';
GO

---------------------------------------------------------------- 2a. index for the appointment pointer
IF NOT EXISTS (SELECT 1 FROM sys.indexes
                WHERE object_id = OBJECT_ID('dbo.patient_encounters')
                  AND name = 'IX_patient_encounters_appointment')
BEGIN
    CREATE NONCLUSTERED INDEX IX_patient_encounters_appointment
        ON dbo.patient_encounters (appointment_id);
    PRINT '  patient_encounters: added IX_patient_encounters_appointment';
END
ELSE
    PRINT '  patient_encounters: IX_patient_encounters_appointment already present';
GO

---------------------------------------------------------------- 2b. FK_encounter_appointment
-- Only when nothing is orphaned. Never fails the migration over existing data.
IF EXISTS (SELECT 1 FROM sys.foreign_keys f
             JOIN sys.foreign_key_columns fc ON fc.constraint_object_id = f.object_id
             JOIN sys.columns pc ON pc.object_id = fc.parent_object_id AND pc.column_id = fc.parent_column_id
            WHERE f.parent_object_id = OBJECT_ID('dbo.patient_encounters')
              AND f.referenced_object_id = OBJECT_ID('dbo.appointments')
              AND pc.name = 'appointment_id')
    PRINT '  patient_encounters.appointment_id: foreign key to appointments already present';
ELSE
BEGIN
    DECLARE @orphans INT = (
        SELECT COUNT(*)
          FROM dbo.patient_encounters e
         WHERE e.appointment_id IS NOT NULL
           AND NOT EXISTS (SELECT 1 FROM dbo.appointments a
                            WHERE a.appointment_id = e.appointment_id));

    IF @orphans > 0
    BEGIN
        PRINT '  patient_encounters.appointment_id: FK_encounter_appointment NOT added -- '
            + CAST(@orphans AS varchar(10))
            + ' encounter(s) point at an appointment that does not exist.';
        PRINT '  Repair those rows with a one-off script (null the pointer or restore the appointment), then re-run this migration.';
    END
    ELSE
    BEGIN
        ALTER TABLE dbo.patient_encounters WITH CHECK
            ADD CONSTRAINT FK_encounter_appointment FOREIGN KEY (appointment_id)
            REFERENCES dbo.appointments (appointment_id)
            ON DELETE NO ACTION ON UPDATE NO ACTION;
        PRINT '  patient_encounters.appointment_id: added FK_encounter_appointment (NO ACTION)';
    END
END
GO
