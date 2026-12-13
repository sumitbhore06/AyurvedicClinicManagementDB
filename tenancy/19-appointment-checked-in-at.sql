/*
    When the patient actually arrived for an appointment.

    ---------------------------------------------------------------- the problem

    The Dashboard's "Check In" set the appointment to Confirmed (issue #43 in the UI repo).
    Confirmed already means "the booking is confirmed", so once a patient was checked in
    nothing outside the Dashboard could tell an arrival from a confirmed booking: the
    Appointments screen listed both as Confirmed, its filters had no arrived state, and an
    accidental check-in could not be taken back.

    ---------------------------------------------------------------- what this adds

      checked_in_at   DATETIME2(0) NULL   -- when reception checked the patient in (UTC)

    NULL means not checked in. It is a timestamp rather than a new appointment_status value
    on purpose:

      * Check-in still sets the status to Confirmed, which both worklists already read as
        "arrived and waiting", so nothing that reads the status has to change. What the
        timestamp adds is the difference between an arrival (Confirmed, checked_in_at set)
        and a booking confirmed by phone (Confirmed, checked_in_at NULL).
      * The appointment_status CHECK constraint and the appointment_history action_type
        vocabulary stay as they are.
      * Undoing an accidental check-in clears it again; the API returns the appointment to
        Scheduled at the same time.

    ---------------------------------------------------------------- backfill

    None. Earlier check-ins were recorded only as Confirmed, which cannot be told apart
    from a confirmed booking, so no past arrival is invented here.

    Idempotent. Safe to re-run: the column is added only if absent.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET QUOTED_IDENTIFIER ON;
GO

---------------------------------------------------------------- guard
IF OBJECT_ID('dbo.appointments', 'U') IS NULL
BEGIN
    THROW 51019, 'dbo.appointments does not exist. Apply the baseline schema first.', 1;
END
GO

---------------------------------------------------------------- the column
IF COL_LENGTH('dbo.appointments', 'checked_in_at') IS NULL
BEGIN
    ALTER TABLE dbo.appointments ADD checked_in_at DATETIME2(0) NULL;
END
GO
