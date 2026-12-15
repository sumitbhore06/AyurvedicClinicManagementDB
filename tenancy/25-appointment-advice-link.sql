/*
    An appointment booked from a therapy advice records which advice it came from (UI #244).

      adds  appointments.advice_procedure_id  int NULL   panchkarma_procedures.procedure_id
      adds  FK_appointments_advice_procedure            ON DELETE NO ACTION
      adds  IX_appointments_advice_procedure (tenant_id, advice_procedure_id) WHERE NOT NULL

    Backfill: none. Existing appointments were never linked.
    Idempotent. Safe to re-run.
*/
SET NOCOUNT ON;

IF COL_LENGTH('dbo.appointments', 'advice_procedure_id') IS NULL
    ALTER TABLE dbo.appointments ADD advice_procedure_id int NULL;
GO

IF NOT EXISTS (SELECT 1 FROM sys.foreign_keys WHERE name = N'FK_appointments_advice_procedure')
    ALTER TABLE dbo.appointments WITH CHECK
        ADD CONSTRAINT FK_appointments_advice_procedure
        FOREIGN KEY (advice_procedure_id) REFERENCES dbo.panchkarma_procedures (procedure_id);
GO

IF NOT EXISTS (SELECT 1 FROM sys.indexes
               WHERE object_id = OBJECT_ID(N'dbo.appointments') AND name = N'IX_appointments_advice_procedure')
    CREATE NONCLUSTERED INDEX IX_appointments_advice_procedure
        ON dbo.appointments (tenant_id, advice_procedure_id)
        WHERE advice_procedure_id IS NOT NULL;
GO
