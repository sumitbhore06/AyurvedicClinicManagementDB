/*
    Gives the administrative access levels the section and field rights of the screens
    they already hold (API #86).

    Sections and fields were registered (seed-access-rights-data.sql) but no level was
    granted any of them, not even "Full System Access", whose description promises every
    screen with full CRUD. The browser treats a missing field rule as hidden, so forms
    that use field rights showed an administrator no fields at all.

    Scope, deliberately narrow:
      * Only the administrative levels: the ones that can write to Manage Access Rights,
        Users or Roles. The same rule seed-settings-screen.sql uses. A restricted level is
        left for the clinic to configure, because hiding fields is what field rights are for.
      * Only sections of screens the level already holds, with the rights it has on that
        screen. No level gains a screen here.
      * Rows that already exist are not touched, so a clinic that has tuned a level keeps
        its choices.

    Per clinic: each grant carries the level's own tenant_id.
    Idempotent. Safe to re-run.
*/
SET NOCOUNT ON;
SET QUOTED_IDENTIFIER ON;
GO

------------------------------------------------------------------ sections
;WITH administrative AS (
    SELECT DISTINCT als.access_level_id
    FROM dbo.access_level_screens als
    JOIN dbo.screens s ON s.screen_id = als.screen_id
    WHERE s.screen_name IN (N'Manage Access Rights', N'Users', N'Roles')
      AND als.is_deleted = 0 AND als.is_write = 1
),
held AS (
    SELECT als.tenant_id, als.access_level_id, als.screen_id,
           als.is_view, als.is_read, als.is_write, als.is_delete
    FROM dbo.access_level_screens als
    JOIN administrative a ON a.access_level_id = als.access_level_id
    WHERE als.is_deleted = 0 AND als.is_view = 1
)
INSERT INTO dbo.access_level_sections
    (tenant_id, access_level_id, section_id, is_view, is_read, is_write, is_delete)
SELECT h.tenant_id, h.access_level_id, sec.section_id, h.is_view, h.is_read, h.is_write, h.is_delete
FROM held h
JOIN dbo.sections sec ON sec.screen_id = h.screen_id AND sec.is_deleted = 0
WHERE NOT EXISTS (SELECT 1 FROM dbo.access_level_sections x
                  WHERE x.access_level_id = h.access_level_id AND x.section_id = sec.section_id);
PRINT '  section rights added : ' + CAST(@@ROWCOUNT AS VARCHAR);
GO

------------------------------------------------------------------ fields
;WITH administrative AS (
    SELECT DISTINCT als.access_level_id
    FROM dbo.access_level_screens als
    JOIN dbo.screens s ON s.screen_id = als.screen_id
    WHERE s.screen_name IN (N'Manage Access Rights', N'Users', N'Roles')
      AND als.is_deleted = 0 AND als.is_write = 1
),
held AS (
    SELECT als.tenant_id, als.access_level_id, als.screen_id,
           als.is_view, als.is_read, als.is_write, als.is_delete
    FROM dbo.access_level_screens als
    JOIN administrative a ON a.access_level_id = als.access_level_id
    WHERE als.is_deleted = 0 AND als.is_view = 1
)
INSERT INTO dbo.access_level_section_fields
    (tenant_id, access_level_id, section_field_id, is_view, is_read, is_write, is_delete, is_required)
SELECT h.tenant_id, h.access_level_id, sf.section_field_id,
       h.is_view, h.is_read, h.is_write, h.is_delete, sf.is_system_required
FROM held h
JOIN dbo.section_fields sf ON sf.screen_id = h.screen_id AND sf.is_deleted = 0
WHERE NOT EXISTS (SELECT 1 FROM dbo.access_level_section_fields x
                  WHERE x.access_level_id = h.access_level_id AND x.section_field_id = sf.section_field_id);
PRINT '  field rights added   : ' + CAST(@@ROWCOUNT AS VARCHAR);
GO

------------------------------------------------------------------ report
SELECT al.access_level_name,
       (SELECT COUNT(*) FROM dbo.access_level_sections x
         WHERE x.access_level_id = al.access_level_id AND x.is_deleted = 0)       AS sections,
       (SELECT COUNT(*) FROM dbo.access_level_section_fields x
         WHERE x.access_level_id = al.access_level_id AND x.is_deleted = 0)       AS fields
FROM dbo.access_levels al
WHERE al.is_deleted = 0
ORDER BY al.access_level_name;
