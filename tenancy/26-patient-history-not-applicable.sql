/*
    A required patient-history tab can be marked "None / Not applicable" (UI #69).

      adds  patients.history_not_applicable_tabs  nvarchar(500) NULL
            Comma-separated keys of the history tabs marked Not applicable for this patient,
            e.g. 'medical_history,family_history'. NULL or empty: none.
      adds  CK_patients_history_not_applicable_tabs  lower-case letters, digits, '_' and ','

    A column on patients rather than a new table: the marks describe the patient, patients is
    already clinic-scoped, and a new table would need a new tenancy classification.

    Backfill: none.
    Idempotent. Safe to re-run.
*/
SET NOCOUNT ON;

IF COL_LENGTH('dbo.patients', 'history_not_applicable_tabs') IS NULL
    ALTER TABLE dbo.patients ADD history_not_applicable_tabs nvarchar(500) NULL;
GO

IF NOT EXISTS (SELECT 1 FROM sys.check_constraints WHERE name = N'CK_patients_history_not_applicable_tabs')
    ALTER TABLE dbo.patients WITH CHECK
        ADD CONSTRAINT CK_patients_history_not_applicable_tabs
        CHECK (history_not_applicable_tabs IS NULL
               OR history_not_applicable_tabs NOT LIKE N'%[^a-z0-9_,]%' COLLATE Latin1_General_BIN);
GO
