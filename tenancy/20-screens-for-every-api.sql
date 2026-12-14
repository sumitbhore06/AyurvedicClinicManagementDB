/*
    Registers the eight screens the API now needs so that every endpoint can declare one.

    ---------------------------------------------------------------- the problem

    Several controllers were guarded by no screen at all, because the menu they belong to
    never had a screen registered: Inventory, Purchase Orders, Stock Alerts, the Pharmacy
    Counter and the four Panchakarma/therapist pages all exist as MENUS (so the sidebar
    shows them) but not as SCREENS (so access rights could not grant or withhold them).
    StockTransactions even names "Stock Alerts" in its guard although nothing ever
    registered it.

    The API now puts a screen requirement on every action, and an unregistered screen is
    refused by the access-rights guard rather than waved through. This script is therefore
    a precondition for those endpoints working at all.

    DEPLOY ORDER IS LOAD-BEARING: apply this BEFORE the API build that requires the
    screens. The other way round, every one of these endpoints refuses everybody.

    ---------------------------------------------------------------- what it does

      1. Registers each screen (if missing, matched by screen_name), taking menu_id and
         screen_route from the menu that carries the same route. If a menu route is
         missing the script refuses (THROW 51020) instead of inserting an orphan screen.
         Screens are shared product data, so no tenant_id on the screen rows.

      2. Grants each screen per clinic, to every active access level that can already SEE
         the screen's menu (access_level_menus.is_view = 1). Reaching the page already
         meant reaching its API, so this preserves what people could do; it does not widen
         it. tenant_id comes from the access level, as in seed-settings-screen.sql.

           view + read   always
           write         when the level writes or deletes on the Appointments screen,
                         or is administrative (deletes on Manage Access Rights), or the
                         screen is Panchakarma Queue (therapists start sessions from it)
           delete        Therapist Schedules, Panchakarma Rooms, Panchakarma Therapies and
                         Panchakarma Queue: delete = write (whoever gets write also gets
                         delete). Before this change the API had no check on those
                         endpoints, so Front Desk could already delete therapist
                         schedules, rooms and therapies; this keeps that working.
                         Inventory, Purchase Orders, Stock Alerts, Pharmacy Counter:
                         only when administrative.

         Nothing that worked before is narrowed: every level that could reach a page
         still reaches it with at least the rights it effectively had.

         Only live screens (is_deleted = 0) receive grants. dbo.screens has an unfiltered
         UNIQUE(screen_name), so a SOFT-DELETED screen with one of these names would block
         the insert: the script refuses up front (THROW 51020) naming it, rather than
         failing midway. Restore or rename that row first. If duplicate live names exist,
         the lowest screen_id is used.

         Rows that already exist for (access level, screen) are left exactly as they are,
         so a re-run never overrides a grant somebody has since edited.

    Clinics created AFTER this runs are not covered by it: their grants come from
    ClinicBaseline in the API.

    Manifest position: the very END, after the seeds. It reads the access levels, menus and
    the Appointments / Manage Access Rights screens that the seeds create, so it must see
    their final state.

    Idempotent. Safe to re-run. All-or-nothing: one transaction.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET QUOTED_IDENTIFIER ON;
GO

DECLARE @wanted TABLE (screen_name NVARCHAR(255) PRIMARY KEY, screen_description NVARCHAR(500), menu_route NVARCHAR(200));
INSERT INTO @wanted (screen_name, screen_description, menu_route) VALUES
    (N'Inventory',              N'Medicine stock and stock movements',           N'/inventory'),
    (N'Purchase Orders',        N'Raise and receive purchase orders',            N'/purchase-orders'),
    (N'Stock Alerts',           N'Low-stock and expiry alerts',                  N'/stock-alerts'),
    (N'Pharmacy Counter',       N'Dispense prescriptions at the counter',        N'/pharmacy-dispense'),
    (N'Panchakarma Queue',      N'Run Panchakarma sessions from the worklist',   N'/panchakarma-worklist'),
    (N'Panchakarma Therapies',  N'Manage the Panchakarma therapy master',        N'/panchakarma-therapies'),
    (N'Panchakarma Rooms',      N'Manage therapy rooms',                         N'/panchakarma-rooms'),
    (N'Therapist Schedules',    N'Manage therapist diaries and slots',           N'/therapist-schedules');

------------------------------------------------------------------ guard
DECLARE @missing NVARCHAR(500) = NULL;
SELECT @missing = CONCAT(@missing + N', ', w.menu_route)
  FROM @wanted w
 WHERE NOT EXISTS (SELECT 1 FROM dbo.menus m WHERE m.menu_route = w.menu_route AND m.is_deleted = 0);

IF @missing IS NOT NULL
BEGIN
    -- Refuse rather than corrupt: a screen with no menu could never be granted by menu.
    DECLARE @msg NVARCHAR(2000) = N'No menu exists for route(s): ' + @missing
        + N'. Apply seed-access-rights-data.sql and seed-role-access-baseline.sql first.';
    THROW 51020, @msg, 1;
END

-- A soft-deleted screen with one of these names would collide with UNIQUE(screen_name).
DECLARE @deletedOnly NVARCHAR(500) = NULL;
SELECT @deletedOnly = CONCAT(@deletedOnly + N', ', w.screen_name)
  FROM @wanted w
 WHERE EXISTS (SELECT 1 FROM dbo.screens s WHERE s.screen_name = w.screen_name AND s.is_deleted = 1)
   AND NOT EXISTS (SELECT 1 FROM dbo.screens s WHERE s.screen_name = w.screen_name AND s.is_deleted = 0);

IF @deletedOnly IS NOT NULL
BEGIN
    DECLARE @msg2 NVARCHAR(2000) = N'Screen(s) exist only as soft-deleted rows: ' + @deletedOnly
        + N'. screen_name is unique, so restore (is_deleted = 0) or rename those rows, then re-run.';
    THROW 51020, @msg2, 1;
END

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
-- Live rows only, and one row per name even if duplicates exist.
DECLARE @appointmentsId INT = (SELECT TOP (1) screen_id FROM dbo.screens
                                WHERE screen_name = N'Appointments' AND is_deleted = 0 ORDER BY screen_id);
DECLARE @manageRightsId INT = (SELECT TOP (1) screen_id FROM dbo.screens
                                WHERE screen_name = N'Manage Access Rights' AND is_deleted = 0 ORDER BY screen_id);

;WITH levels AS (
    SELECT al.access_level_id, al.tenant_id,
           CASE WHEN EXISTS (SELECT 1 FROM dbo.access_level_screens a
                              WHERE a.access_level_id = al.access_level_id AND a.screen_id = @appointmentsId
                                AND a.is_deleted = 0 AND a.is_active = 1 AND (a.is_write = 1 OR a.is_delete = 1))
                THEN 1 ELSE 0 END AS writes_appointments,
           CASE WHEN EXISTS (SELECT 1 FROM dbo.access_level_screens a
                              WHERE a.access_level_id = al.access_level_id AND a.screen_id = @manageRightsId
                                AND a.is_deleted = 0 AND a.is_active = 1 AND a.is_delete = 1)
                THEN 1 ELSE 0 END AS administrative
      FROM dbo.access_levels al
     WHERE al.is_deleted = 0 AND al.is_active = 1
)
INSERT INTO dbo.access_level_screens
    (tenant_id, access_level_id, screen_id, is_view, is_read, is_write, is_delete)
SELECT l.tenant_id, l.access_level_id, s.screen_id, 1, 1,
       g.can_write,
       CASE WHEN s.screen_name IN (N'Therapist Schedules', N'Panchakarma Rooms',
                                   N'Panchakarma Therapies', N'Panchakarma Queue')
            THEN g.can_write ELSE l.administrative END
  FROM levels l
  JOIN dbo.screens s ON s.screen_name IN (SELECT screen_name FROM @wanted)
                    AND s.is_deleted = 0
                    AND s.screen_id = (SELECT TOP (1) s2.screen_id FROM dbo.screens s2
                                        WHERE s2.screen_name = s.screen_name AND s2.is_deleted = 0
                                        ORDER BY s2.screen_id)
  CROSS APPLY (SELECT CASE WHEN l.writes_appointments = 1 OR l.administrative = 1
                             OR s.screen_name = N'Panchakarma Queue' THEN 1 ELSE 0 END AS can_write) g
  JOIN dbo.access_level_menus alm
        ON alm.access_level_id = l.access_level_id AND alm.menu_id = s.menu_id
       AND alm.is_view = 1 AND alm.is_active = 1 AND alm.is_deleted = 0
 WHERE NOT EXISTS (SELECT 1 FROM dbo.access_level_screens x
                    WHERE x.access_level_id = l.access_level_id AND x.screen_id = s.screen_id);
PRINT '  grants added: ' + CAST(@@ROWCOUNT AS VARCHAR);

COMMIT TRANSACTION;

------------------------------------------------------------------ report
SELECT s.screen_name + ' : ' + CAST(COUNT(als.access_level_screen_id) AS VARCHAR) + ' access level(s) granted'
  FROM dbo.screens s
  LEFT JOIN dbo.access_level_screens als ON als.screen_id = s.screen_id AND als.is_deleted = 0
 WHERE s.is_deleted = 0
   AND s.screen_name IN (N'Inventory', N'Purchase Orders', N'Stock Alerts', N'Pharmacy Counter',
                         N'Panchakarma Queue', N'Panchakarma Therapies', N'Panchakarma Rooms',
                         N'Therapist Schedules')
 GROUP BY s.screen_name;
GO
