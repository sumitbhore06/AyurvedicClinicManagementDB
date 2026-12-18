/*
    Gives an access level the screen behind a menu it already shows (DB #36).

    On Heal and Care the Pharmacy level showed Pharmacy Counter, Inventory, Purchase Orders and
    Stock Alerts in its menu without their screens, and the Nursing level showed Panchakarma
    Queue without its screen. The API guards those pages by screen ([RequiresScreen]), so a
    pharmacist opened the page and was refused (403) on every dispense, order and stock change.

    For each of the five screens below, every active access level that holds the screen's menu
    (by the menu's route) and has no row at all for the screen is granted it with view, read and
    write. Delete is not granted: a level that should delete is ticked in Manage Access Rights.
    tenant_id comes from the access level, as in 27-screens-slots-reminders.sql.

    A level that already has a row for the screen, granted or deliberately turned off, is left
    exactly as it is, so a re-run never overrides an edit made in Manage Access Rights. Levels
    are matched by what they hold, not by name: clinics name their levels themselves.

    Manifest position: the late data section, after the seeds (it reads their menus and screens).

    Idempotent. Safe to re-run. All-or-nothing: one transaction.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET QUOTED_IDENTIFIER ON;
GO

DECLARE @pairs TABLE (screen_name NVARCHAR(255) PRIMARY KEY, menu_route NVARCHAR(200) NOT NULL);
INSERT INTO @pairs (screen_name, menu_route) VALUES
    (N'Pharmacy Counter',  N'/pharmacy-dispense'),
    (N'Inventory',         N'/inventory'),
    (N'Purchase Orders',   N'/purchase-orders'),
    (N'Stock Alerts',      N'/stock-alerts'),
    (N'Panchakarma Queue', N'/panchakarma-worklist');

------------------------------------------------------------------ guard
DECLARE @missing NVARCHAR(1000) = NULL;
SELECT @missing = CONCAT(@missing + N', ', p.screen_name)
  FROM @pairs p
 WHERE NOT EXISTS (SELECT 1 FROM dbo.screens s WHERE s.screen_name = p.screen_name AND s.is_deleted = 0);

IF @missing IS NOT NULL
BEGIN
    DECLARE @msg NVARCHAR(2000) = N'Screen(s) not registered: ' + @missing
        + N'. Apply the access-rights seeds (seed-role-access-baseline.sql, seed-screen-authorization.sql) first.';
    THROW 51028, @msg, 1;
END

BEGIN TRANSACTION;

INSERT INTO dbo.access_level_screens
    (tenant_id, access_level_id, screen_id, is_view, is_read, is_write, is_delete)
SELECT DISTINCT al.tenant_id, al.access_level_id, s.screen_id, 1, 1, 1, 0
  FROM @pairs p
  JOIN dbo.menus m              ON m.menu_route = p.menu_route AND m.is_deleted = 0
  JOIN dbo.access_level_menus alm ON alm.menu_id = m.menu_id
                                 AND alm.is_view = 1 AND alm.is_active = 1 AND alm.is_deleted = 0
  JOIN dbo.access_levels al     ON al.access_level_id = alm.access_level_id
                                 AND al.is_active = 1 AND al.is_deleted = 0
  JOIN dbo.screens s            ON s.screen_name = p.screen_name AND s.is_deleted = 0
                                 AND s.screen_id = (SELECT TOP (1) s2.screen_id FROM dbo.screens s2
                                                     WHERE s2.screen_name = p.screen_name AND s2.is_deleted = 0
                                                     ORDER BY s2.screen_id)
 WHERE NOT EXISTS (SELECT 1 FROM dbo.access_level_screens x
                    WHERE x.access_level_id = al.access_level_id AND x.screen_id = s.screen_id);
PRINT '  grants added: ' + CAST(@@ROWCOUNT AS VARCHAR);

COMMIT TRANSACTION;

------------------------------------------------------------------ report
-- Levels still showing one of these menus without its screen (should be none).
SELECT al.access_level_name + ' : ' + p.screen_name + ' menu without its screen'
  FROM @pairs p
  JOIN dbo.menus m                ON m.menu_route = p.menu_route AND m.is_deleted = 0
  JOIN dbo.access_level_menus alm ON alm.menu_id = m.menu_id AND alm.is_view = 1
                                 AND alm.is_active = 1 AND alm.is_deleted = 0
  JOIN dbo.access_levels al       ON al.access_level_id = alm.access_level_id
                                 AND al.is_active = 1 AND al.is_deleted = 0
 WHERE NOT EXISTS (SELECT 1 FROM dbo.access_level_screens x
                     JOIN dbo.screens s ON s.screen_id = x.screen_id AND s.screen_name = p.screen_name
                    WHERE x.access_level_id = al.access_level_id AND x.is_deleted = 0);
GO
