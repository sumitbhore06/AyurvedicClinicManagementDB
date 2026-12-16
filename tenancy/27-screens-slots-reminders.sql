/*
    Gives Slots & Schedules and Reminders screens of their own (API #121).

    Both pages were governed by the Appointments screen, so any level that could change an
    appointment could also generate, block and delete slots, change doctors' schedules and
    edit reminders - a Doctor could not be given the rota read-only. The API now asks for
    "Slots & Schedules" on the slot and doctor-schedule changes, and "Reminders" on reminder
    changes; reading both stays under Appointments, because booking and the top bar read them.

    DEPLOY ORDER IS LOAD-BEARING: apply this BEFORE the API build that requires the screens.
    The other way round, every slot, schedule and reminder change is refused for everybody.

      1. Registers each screen (if missing, matched by screen_name), taking menu_id and
         screen_route from the menu that carries the same route.
      2. Grants each screen, per clinic, to every access level that holds the Appointments
         screen, with EXACTLY that level's Appointments rights (view, read, write, delete).
         These endpoints were guarded by Appointments until now, so nothing that worked before
         is narrowed. To make the rota read-only for doctors, untick Write on Slots & Schedules
         (and Reminders) for the doctors' level in Manage Access Rights. tenant_id comes from
         the access level, as in 20-screens-for-every-api.sql.

         Rows that already exist for (access level, screen) are left exactly as they are, so a
         re-run never overrides a grant somebody has since edited.

    Clinics created AFTER this runs are not covered by it: their grants come from
    ClinicBaseline in the API, where Doctor and Assistant Doctor get both screens read-only.

    Refuses rather than corrupts (THROW 51027): a missing menu route, or a screen name that
    exists only as a soft-deleted row (dbo.screens has an unfiltered UNIQUE(screen_name)).

    Manifest position: the late data section, after tenancy/24-front-desk-no-register-user.sql.
    It reads the menus and the Appointments grants that the seeds and 20 leave behind.

    Idempotent. Safe to re-run. All-or-nothing: one transaction.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET QUOTED_IDENTIFIER ON;
GO

DECLARE @wanted TABLE (screen_name NVARCHAR(255) PRIMARY KEY, screen_description NVARCHAR(500), menu_route NVARCHAR(200));
INSERT INTO @wanted (screen_name, screen_description, menu_route) VALUES
    (N'Slots & Schedules', N'Doctors'' schedules and their appointment slots', N'/appointment-slots'),
    (N'Reminders',         N'Appointment reminders',                           N'/appointment-reminders');

------------------------------------------------------------------ guard
DECLARE @missing NVARCHAR(500) = NULL;
SELECT @missing = CONCAT(@missing + N', ', w.menu_route)
  FROM @wanted w
 WHERE NOT EXISTS (SELECT 1 FROM dbo.menus m WHERE m.menu_route = w.menu_route AND m.is_deleted = 0);

IF @missing IS NOT NULL
BEGIN
    DECLARE @msg NVARCHAR(2000) = N'No menu exists for route(s): ' + @missing
        + N'. Apply seed-access-rights-data.sql first.';
    THROW 51027, @msg, 1;
END

DECLARE @deletedOnly NVARCHAR(500) = NULL;
SELECT @deletedOnly = CONCAT(@deletedOnly + N', ', w.screen_name)
  FROM @wanted w
 WHERE EXISTS (SELECT 1 FROM dbo.screens s WHERE s.screen_name = w.screen_name AND s.is_deleted = 1)
   AND NOT EXISTS (SELECT 1 FROM dbo.screens s WHERE s.screen_name = w.screen_name AND s.is_deleted = 0);

IF @deletedOnly IS NOT NULL
BEGIN
    DECLARE @msg2 NVARCHAR(2000) = N'Screen(s) exist only as soft-deleted rows: ' + @deletedOnly
        + N'. screen_name is unique, so restore (is_deleted = 0) or rename those rows, then re-run.';
    THROW 51027, @msg2, 1;
END

DECLARE @appointmentsId INT = (SELECT TOP (1) screen_id FROM dbo.screens
                                WHERE screen_name = N'Appointments' AND is_deleted = 0 ORDER BY screen_id);
IF @appointmentsId IS NULL
    THROW 51027, N'The Appointments screen does not exist. Apply the access-rights seeds first.', 1;

BEGIN TRANSACTION;

------------------------------------------------------------------ 1. screens
INSERT INTO dbo.screens (screen_name, screen_description, menu_id, screen_route)
SELECT w.screen_name, w.screen_description,
       (SELECT TOP (1) m.menu_id FROM dbo.menus m
         WHERE m.menu_route = w.menu_route AND m.is_deleted = 0 ORDER BY m.menu_id),
       w.menu_route
  FROM @wanted w
 WHERE NOT EXISTS (SELECT 1 FROM dbo.screens s WHERE s.screen_name = w.screen_name AND s.is_deleted = 0);
PRINT '  screens added: ' + CAST(@@ROWCOUNT AS VARCHAR);

------------------------------------------------------------------ 2. grants
-- Each level's live Appointments grant, copied as it is onto each new screen.
INSERT INTO dbo.access_level_screens
    (tenant_id, access_level_id, screen_id, is_view, is_read, is_write, is_delete)
SELECT a.tenant_id, a.access_level_id, s.screen_id, a.is_view, a.is_read, a.is_write, a.is_delete
  FROM dbo.access_level_screens a
  JOIN dbo.access_levels al ON al.access_level_id = a.access_level_id
                           AND al.is_deleted = 0 AND al.is_active = 1
  JOIN dbo.screens s ON s.screen_name IN (SELECT screen_name FROM @wanted)
                    AND s.is_deleted = 0
                    AND s.screen_id = (SELECT TOP (1) s2.screen_id FROM dbo.screens s2
                                        WHERE s2.screen_name = s.screen_name AND s2.is_deleted = 0
                                        ORDER BY s2.screen_id)
 WHERE a.screen_id = @appointmentsId
   AND a.is_deleted = 0 AND a.is_active = 1
   AND NOT EXISTS (SELECT 1 FROM dbo.access_level_screens x
                    WHERE x.access_level_id = a.access_level_id AND x.screen_id = s.screen_id);
PRINT '  grants added: ' + CAST(@@ROWCOUNT AS VARCHAR);

COMMIT TRANSACTION;

------------------------------------------------------------------ report
SELECT s.screen_name + ' : ' + CAST(COUNT(als.access_level_screen_id) AS VARCHAR) + ' access level(s) granted'
  FROM dbo.screens s
  LEFT JOIN dbo.access_level_screens als ON als.screen_id = s.screen_id AND als.is_deleted = 0
 WHERE s.is_deleted = 0
   AND s.screen_name IN (N'Slots & Schedules', N'Reminders')
 GROUP BY s.screen_name;
GO
