/*
    The Front Desk access level stops showing the Register User menu.

    ---------------------------------------------------------------- the problem

    Every clinic was provisioned with a "Front Desk" access level whose menus included
    Register User (/register-user), but whose screens did not include Manage Users. Creating
    a login needs write on Manage Users, so a receptionist saw the menu, opened the page and
    had every save refused (API #119). The API's provisioning baseline no longer grants the
    menu to new clinics; this takes it away from existing ones.

    ---------------------------------------------------------------- what this changes

      dbo.access_level_menus   the Front Desk level's grant of the Register User menu is
                               switched off: is_view = 0, is_active = 0, is_deleted = 1.
                               The row is kept, so the change can be seen and undone.

    A clinic whose Front Desk level has been given write on Manage Users keeps the menu:
    there the page works, and someone chose that on purpose.
    Other access levels, and other menus, are not touched.

    ---------------------------------------------------------------- backfill

    None beyond the change above. Idempotent. Safe to re-run: a second run finds nothing
    left to switch off.
*/
SET NOCOUNT ON;

IF OBJECT_ID(N'dbo.access_level_menus') IS NULL
   OR OBJECT_ID(N'dbo.access_levels') IS NULL
   OR OBJECT_ID(N'dbo.menus') IS NULL
   OR OBJECT_ID(N'dbo.access_level_screens') IS NULL
   OR OBJECT_ID(N'dbo.screens') IS NULL
    THROW 51024, '24-front-desk-no-register-user: the access-rights tables do not exist; nothing was changed.', 1;

IF COL_LENGTH('dbo.access_level_menus', 'tenant_id') IS NULL
    THROW 51024, '24-front-desk-no-register-user: dbo.access_level_menus has no tenant_id. Apply 01-add-tenant-and-branch.sql first.', 1;
GO

UPDATE alm
SET    alm.is_view    = 0,
       alm.is_active  = 0,
       alm.is_deleted = 1,
       alm.updated_at = SYSUTCDATETIME()
FROM   dbo.access_level_menus alm
JOIN   dbo.access_levels al ON al.access_level_id = alm.access_level_id
JOIN   dbo.menus m          ON m.menu_id          = alm.menu_id
WHERE  al.access_level_name = N'Front Desk'
  AND  (m.menu_route = N'/register-user' OR m.menu_url = N'/register-user')
  AND  (alm.is_view = 1 OR alm.is_active = 1 OR alm.is_deleted = 0)
  AND  NOT EXISTS (
           SELECT 1
           FROM   dbo.access_level_screens als
           JOIN   dbo.screens s ON s.screen_id = als.screen_id
           WHERE  als.access_level_id = al.access_level_id
             AND  s.screen_name = N'Manage Users'
             AND  als.is_write = 1
             AND  als.is_active = 1
             AND  als.is_deleted = 0);

PRINT CONCAT('24-front-desk-no-register-user: switched off ', @@ROWCOUNT, ' Register User grant(s) on Front Desk levels.');
GO
