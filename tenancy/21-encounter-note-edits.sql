/*
    Encounter notes remember when, and by whom, they were last edited.

    ---------------------------------------------------------------- the problem

    dbo.encounter_notes records who wrote a note (created_by) and when (created_at) but
    nothing about an edit. A note could be rewritten and the record would still read as the
    original author's original text, with no sign that anyone had changed it.

    ---------------------------------------------------------------- what this adds

      updated_at  DATETIME2(7) NULL   -- when the note was last edited (UTC); NULL = never edited
      updated_by  INT NULL            -- the USER who last edited it; NULL = never edited

    created_by holds a USER id, and so does updated_by. No foreign key, matching created_by
    on this table and the other audit-actor columns in the schema.

    Additive only: every existing row keeps working untouched (both columns nullable), and
    an older API build that does not know the columns is unaffected.

    Idempotent. Safe to re-run: each column is added only if absent.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET QUOTED_IDENTIFIER ON;
GO

---------------------------------------------------------------- guard
IF OBJECT_ID('dbo.encounter_notes', 'U') IS NULL
BEGIN
    -- Refuse rather than corrupt: there is nothing to add the columns to.
    THROW 51021, 'dbo.encounter_notes does not exist. Build the schema first (baseline or the tenancy migrations).', 1;
END
GO

---------------------------------------------------------------- 1. the columns
IF COL_LENGTH('dbo.encounter_notes', 'updated_at') IS NULL
BEGIN
    ALTER TABLE dbo.encounter_notes ADD updated_at DATETIME2(7) NULL;
    PRINT '  encounter_notes.updated_at added';
END
ELSE
    PRINT '  encounter_notes.updated_at already present';
GO

IF COL_LENGTH('dbo.encounter_notes', 'updated_by') IS NULL
BEGIN
    ALTER TABLE dbo.encounter_notes ADD updated_by INT NULL;
    PRINT '  encounter_notes.updated_by added';
END
ELSE
    PRINT '  encounter_notes.updated_by already present';
GO

---------------------------------------------------------------- report
SELECT 'encounter notes: ' + CAST(COUNT(*) AS VARCHAR)
     + ', edited: ' + CAST(SUM(CASE WHEN updated_at IS NOT NULL THEN 1 ELSE 0 END) AS VARCHAR)
  FROM dbo.encounter_notes;
GO
