/*
    A doctor's registration number is unique in the clinic only when it is given.

    ---------------------------------------------------------------- the problem

    02-rescope-constraints.sql made doctors.registration_number unique per clinic with a
    UNIQUE constraint on (tenant_id, registration_number). SQL Server treats NULLs as equal
    in a unique constraint, so a clinic could hold only ONE doctor without a registration
    number: the second was refused with a duplicate-key error (API issue #120, "Creating a
    Doctor staff record answers 409 'That already exists'"). The staff table already does
    this correctly, with a filtered index (UX_staff_registration_number ... WHERE
    registration_number IS NOT NULL), and the API model expects the same of doctors.

    ---------------------------------------------------------------- what this changes

      drops   UQ_doctors_registration_number   UNIQUE (tenant_id, registration_number)
      adds    UX_doctors_registration_number   UNIQUE (tenant_id, registration_number)
                                               WHERE registration_number IS NOT NULL

    Two doctors of one clinic still cannot share a number; any number of doctors may have
    none. The API now also requires a registration number for a Doctor or Assistant Doctor
    added from Staff, so the NULL case is for older rows and doctors added elsewhere.

    ---------------------------------------------------------------- backfill

    None. Every row the old constraint allowed, the new index allows.

    Idempotent. Safe to re-run.
*/
SET NOCOUNT ON;
SET QUOTED_IDENTIFIER ON;
GO

IF EXISTS (SELECT 1 FROM sys.key_constraints
           WHERE name = N'UQ_doctors_registration_number' AND parent_object_id = OBJECT_ID(N'dbo.doctors'))
BEGIN
    ALTER TABLE dbo.doctors DROP CONSTRAINT UQ_doctors_registration_number;
    PRINT '  dropped UQ_doctors_registration_number';
END
GO

IF NOT EXISTS (SELECT 1 FROM sys.indexes
               WHERE name = N'UX_doctors_registration_number' AND object_id = OBJECT_ID(N'dbo.doctors'))
BEGIN
    CREATE UNIQUE NONCLUSTERED INDEX UX_doctors_registration_number
        ON dbo.doctors (tenant_id, registration_number)
        WHERE registration_number IS NOT NULL;
    PRINT '  created UX_doctors_registration_number (filtered: registration_number IS NOT NULL)';
END
GO
