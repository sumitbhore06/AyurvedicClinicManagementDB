/*
    Access-rights data every clinic needs before its Settings screens behave (API issues
    #86, #87, #88).

    ---------------------------------------------------------------- the problems

    #87  "Full System Access" is described as "Every menu and every screen, full CRUD", but
         seed-role-access-baseline.sql grants only what existed when it ran. Screens
         registered after it (All Branches among them) were in no level, so their pages
         were open to nobody, administrators included.
    #86  No level granted any section or field right. The app now treats a field with no
         rule as visible (UI #175), but an administrator's level should still hold every
         section and field, so tightening a field for another level never hides it from
         the people who manage the rules.
    #88  The Nurse and Pharmacist roles were mapped to no access group, so a login holding
         only one of them signed in to an empty app.

    ---------------------------------------------------------------- what this does, per clinic

      1. Full System Access gets every menu, screen, section and section field, all rights.
         All Branches included: the level's own description promises it, and the person
         holding it is the one who grants it to anyone else. (seed-all-branches-permission.sql
         left it to nobody; a clinic that wants its administrators kept to one branch can
         untick it on Manage Access Rights, as before.)
      2. A "Pharmacy Access" group and level for Pharmacist: Pharmacy Counter, Medicines,
         Inventory, Suppliers, Purchase Orders, Stock Alerts and Bulk Import / Export.
      3. A "Nursing Access" group and level for Nurse: Patients, Appointments, Doctor
         Worklist, Panchakarma Queue and Reminders, with no delete.
      Groups and levels are created only in clinics that have the role, and an existing
      mapping is never removed, so a clinic that already set these up keeps its choices.

    Runs after the seed scripts (see deploy/manifest.txt): it needs the full catalogue.
    Idempotent. Safe to re-run.
*/
SET NOCOUNT ON;
SET QUOTED_IDENTIFIER ON;
SET XACT_ABORT ON;
GO

BEGIN TRANSACTION;

------------------------------------------------------------------ 1. Full System Access: everything
;WITH lvl AS (
    SELECT access_level_id, tenant_id FROM dbo.access_levels
    WHERE access_level_name = N'Full System Access' AND is_deleted = 0
)
MERGE dbo.access_level_menus AS t
USING (SELECT l.access_level_id, l.tenant_id, m.menu_id
       FROM lvl l CROSS JOIN dbo.menus m WHERE m.is_deleted = 0) AS s
ON t.access_level_id = s.access_level_id AND t.menu_id = s.menu_id
WHEN MATCHED THEN UPDATE SET is_view = 1, is_active = 1, is_deleted = 0
WHEN NOT MATCHED THEN INSERT (tenant_id, access_level_id, menu_id, is_view)
                      VALUES (s.tenant_id, s.access_level_id, s.menu_id, 1);

;WITH lvl AS (
    SELECT access_level_id, tenant_id FROM dbo.access_levels
    WHERE access_level_name = N'Full System Access' AND is_deleted = 0
)
MERGE dbo.access_level_screens AS t
USING (SELECT l.access_level_id, l.tenant_id, s.screen_id
       FROM lvl l CROSS JOIN dbo.screens s WHERE s.is_deleted = 0) AS s
ON t.access_level_id = s.access_level_id AND t.screen_id = s.screen_id
WHEN MATCHED THEN UPDATE SET is_view = 1, is_read = 1, is_write = 1, is_delete = 1, is_active = 1, is_deleted = 0
WHEN NOT MATCHED THEN INSERT (tenant_id, access_level_id, screen_id, is_view, is_read, is_write, is_delete)
                      VALUES (s.tenant_id, s.access_level_id, s.screen_id, 1, 1, 1, 1);

;WITH lvl AS (
    SELECT access_level_id, tenant_id FROM dbo.access_levels
    WHERE access_level_name = N'Full System Access' AND is_deleted = 0
)
MERGE dbo.access_level_sections AS t
USING (SELECT l.access_level_id, l.tenant_id, s.section_id
       FROM lvl l CROSS JOIN dbo.sections s WHERE s.is_deleted = 0) AS s
ON t.access_level_id = s.access_level_id AND t.section_id = s.section_id
WHEN MATCHED THEN UPDATE SET is_view = 1, is_read = 1, is_write = 1, is_delete = 1, is_active = 1, is_deleted = 0
WHEN NOT MATCHED THEN INSERT (tenant_id, access_level_id, section_id, is_view, is_read, is_write, is_delete)
                      VALUES (s.tenant_id, s.access_level_id, s.section_id, 1, 1, 1, 1);

-- is_required is left as each clinic set it: "all rights" is about seeing and editing.
;WITH lvl AS (
    SELECT access_level_id, tenant_id FROM dbo.access_levels
    WHERE access_level_name = N'Full System Access' AND is_deleted = 0
)
MERGE dbo.access_level_section_fields AS t
USING (SELECT l.access_level_id, l.tenant_id, f.section_field_id
       FROM lvl l CROSS JOIN dbo.section_fields f WHERE f.is_deleted = 0) AS s
ON t.access_level_id = s.access_level_id AND t.section_field_id = s.section_field_id
WHEN MATCHED THEN UPDATE SET is_view = 1, is_read = 1, is_write = 1, is_delete = 1, is_active = 1, is_deleted = 0
WHEN NOT MATCHED THEN INSERT (tenant_id, access_level_id, section_field_id, is_view, is_read, is_write, is_delete, is_required)
                      VALUES (s.tenant_id, s.access_level_id, s.section_field_id, 1, 1, 1, 1, 0);

------------------------------------------------------------------ 2 & 3. Pharmacist and Nurse
DECLARE @plan TABLE (
    role_name  NVARCHAR(50),  group_name NVARCHAR(100), group_description NVARCHAR(255),
    level_name NVARCHAR(100), level_description NVARCHAR(255));
INSERT INTO @plan VALUES
    (N'Pharmacist', N'Pharmacy Access', N'Dispensing, medicines and stock',
     N'Pharmacy Access', N'Pharmacy Counter, Medicines, Inventory, Suppliers, Purchase Orders, Stock Alerts, Bulk Import / Export'),
    (N'Nurse', N'Nursing Access', N'Patient care without administration or finance',
     N'Nursing Access', N'Patients, Appointments, Doctor Worklist, Panchakarma Queue and Reminders; no delete');

DECLARE @menus TABLE (level_name NVARCHAR(100), menu_name NVARCHAR(255));
INSERT INTO @menus VALUES
    (N'Pharmacy Access', N'Dashboard'), (N'Pharmacy Access', N'Pharmacy Counter'),
    (N'Pharmacy Access', N'Medicines'), (N'Pharmacy Access', N'Inventory'),
    (N'Pharmacy Access', N'Suppliers'), (N'Pharmacy Access', N'Purchase Orders'),
    (N'Pharmacy Access', N'Stock Alerts'), (N'Pharmacy Access', N'Bulk Import / Export'),
    (N'Nursing Access', N'Dashboard'), (N'Nursing Access', N'Patients'),
    (N'Nursing Access', N'Appointments'), (N'Nursing Access', N'Doctor Worklist'),
    (N'Nursing Access', N'Panchakarma Queue'), (N'Nursing Access', N'Reminders');

DECLARE @screens TABLE (level_name NVARCHAR(100), screen_name NVARCHAR(255),
                        is_view BIT, is_read BIT, is_write BIT, is_delete BIT);
INSERT INTO @screens VALUES
    (N'Pharmacy Access', N'Medicines',            1, 1, 1, 0),
    (N'Pharmacy Access', N'Suppliers',            1, 1, 1, 0),
    (N'Pharmacy Access', N'Bulk Import / Export', 1, 1, 1, 0),
    (N'Nursing Access',  N'Patients',             1, 1, 1, 0),
    (N'Nursing Access',  N'Appointments',         1, 1, 1, 0);

-- The clinics that have each role.
DECLARE @targets TABLE (tenant_id INT, role_id INT, group_name NVARCHAR(100), group_description NVARCHAR(255),
                        level_name NVARCHAR(100), level_description NVARCHAR(255));
INSERT INTO @targets
SELECT r.tenant_id, r.role_id, p.group_name, p.group_description, p.level_name, p.level_description
FROM dbo.roles r JOIN @plan p ON p.role_name = r.role_name
WHERE r.is_deleted = 0;

INSERT INTO dbo.access_groups (tenant_id, access_group_name, access_group_description)
SELECT DISTINCT t.tenant_id, t.group_name, t.group_description
FROM @targets t
WHERE NOT EXISTS (SELECT 1 FROM dbo.access_groups g
                  WHERE g.tenant_id = t.tenant_id AND g.access_group_name = t.group_name AND g.is_deleted = 0);

INSERT INTO dbo.access_levels (tenant_id, access_level_name, access_level_description)
SELECT DISTINCT t.tenant_id, t.level_name, t.level_description
FROM @targets t
WHERE NOT EXISTS (SELECT 1 FROM dbo.access_levels l
                  WHERE l.tenant_id = t.tenant_id AND l.access_level_name = t.level_name AND l.is_deleted = 0);

DECLARE @resolved TABLE (tenant_id INT, role_id INT, access_group_id INT, access_level_id INT, level_name NVARCHAR(100));
INSERT INTO @resolved
SELECT t.tenant_id, t.role_id, g.access_group_id, l.access_level_id, t.level_name
FROM @targets t
JOIN dbo.access_groups g ON g.tenant_id = t.tenant_id AND g.access_group_name = t.group_name AND g.is_deleted = 0
JOIN dbo.access_levels l ON l.tenant_id = t.tenant_id AND l.access_level_name = t.level_name AND l.is_deleted = 0;

INSERT INTO dbo.access_group_access_levels (tenant_id, access_group_id, access_level_id)
SELECT r.tenant_id, r.access_group_id, r.access_level_id
FROM @resolved r
WHERE NOT EXISTS (SELECT 1 FROM dbo.access_group_access_levels x
                  WHERE x.access_group_id = r.access_group_id AND x.access_level_id = r.access_level_id);

INSERT INTO dbo.role_access_groups (tenant_id, role_id, access_group_id)
SELECT r.tenant_id, r.role_id, r.access_group_id
FROM @resolved r
WHERE NOT EXISTS (SELECT 1 FROM dbo.role_access_groups x
                  WHERE x.role_id = r.role_id AND x.access_group_id = r.access_group_id);

INSERT INTO dbo.access_level_menus (tenant_id, access_level_id, menu_id, is_view)
SELECT r.tenant_id, r.access_level_id, m.menu_id, 1
FROM @resolved r
JOIN @menus pm ON pm.level_name = r.level_name
JOIN dbo.menus m ON m.menu_name = pm.menu_name AND m.is_deleted = 0
WHERE NOT EXISTS (SELECT 1 FROM dbo.access_level_menus x
                  WHERE x.access_level_id = r.access_level_id AND x.menu_id = m.menu_id);

INSERT INTO dbo.access_level_screens (tenant_id, access_level_id, screen_id, is_view, is_read, is_write, is_delete)
SELECT r.tenant_id, r.access_level_id, s.screen_id, ps.is_view, ps.is_read, ps.is_write, ps.is_delete
FROM @resolved r
JOIN @screens ps ON ps.level_name = r.level_name
JOIN dbo.screens s ON s.screen_name = ps.screen_name AND s.is_deleted = 0
WHERE NOT EXISTS (SELECT 1 FROM dbo.access_level_screens x
                  WHERE x.access_level_id = r.access_level_id AND x.screen_id = s.screen_id);

COMMIT TRANSACTION;
GO

------------------------------------------------------------------ report
SELECT 'Full System Access levels : ' + CAST(COUNT(*) AS VARCHAR)
FROM dbo.access_levels WHERE access_level_name = N'Full System Access' AND is_deleted = 0;
SELECT 'roles with no access group : ' + CAST(COUNT(*) AS VARCHAR) + '   (0 expected for Nurse and Pharmacist)'
FROM dbo.roles r
WHERE r.is_deleted = 0 AND r.role_name IN (N'Nurse', N'Pharmacist')
  AND NOT EXISTS (SELECT 1 FROM dbo.role_access_groups x WHERE x.role_id = r.role_id AND x.is_deleted = 0);
GO
