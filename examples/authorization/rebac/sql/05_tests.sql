-- Run as a database administrator after 04_seed.sql.
-- Some scenarios intentionally produce SQL permission errors.
SET ROLE app_runtime;

-- 1) A creates a space, automatically becomes an admin member, and adds B as an editor and C as a viewer.
BEGIN;
SET local app.tenant_id = 'aaaaaaaa-0000-0000-0000-000000000000';
INSERT INTO app.spaces(id, name)
  VALUES
  ('11111111-0000-0000-0000-000000000000', 'A-B collaboration');
INSERT INTO app.space_members(space_id, tenant_id, role)
  VALUES
  ('11111111-0000-0000-0000-000000000000', 'bbbbbbbb-0000-0000-0000-000000000000', 'editor'),
  ('11111111-0000-0000-0000-000000000000', 'cccccccc-0000-0000-0000-000000000000', 'viewer');
INSERT INTO app.entries(id, space_id, title)
  VALUES
  ('e0000001-0000-0000-0000-000000000000', '11111111-0000-0000-0000-000000000000', 'Created by A');
COMMIT;

-- 2) B can read, update, and create, but cannot delete A's data.
BEGIN;
SET local app.tenant_id = 'bbbbbbbb-0000-0000-0000-000000000000';
SELECT 'B select ' AS t, COUNT(*) FROM app.entries;
-- One row (updated)
UPDATE app.entries SET title = 'Updated by B'
  WHERE id = 'e0000001-0000-0000-0000-000000000000';
INSERT INTO app.entries(id, space_id, title)
  VALUES
  ('e0000002-0000-0000-0000-000000000000', '11111111-0000-0000-0000-000000000000', 'Created by B');
-- Zero rows (not deleted)
DELETE FROM app.entries
  WHERE id = 'e0000001-0000-0000-0000-000000000000';
COMMIT;

-- 3) B cannot change space_id or created_by_tenant (permission error).
BEGIN;
SET local app.tenant_id = 'bbbbbbbb-0000-0000-0000-000000000000';
-- Error (permission denied)
UPDATE app.entries SET space_id = '22222222-0000-0000-0000-000000000000'
  WHERE id = 'e0000002-0000-0000-0000-000000000000';
ROLLBACK;

BEGIN;
SET local app.tenant_id = 'bbbbbbbb-0000-0000-0000-000000000000';
-- Error (permission denied)
UPDATE app.entries SET created_by_tenant = 'aaaaaaaa-0000-0000-0000-000000000000'
  WHERE id = 'e0000002-0000-0000-0000-000000000000';
ROLLBACK;

-- 4) B cannot add or remove space members (RLS violation).
BEGIN;
SET local app.tenant_id = 'bbbbbbbb-0000-0000-0000-000000000000';
-- Error (RLS violation)
INSERT INTO app.space_members(space_id, tenant_id, role)
  VALUES
  ('11111111-0000-0000-0000-000000000000', 'dddddddd-0000-0000-0000-000000000000', 'viewer');
ROLLBACK;

BEGIN;
SET local app.tenant_id = 'bbbbbbbb-0000-0000-0000-000000000000';
-- Error (RLS violation)
DELETE FROM app.space_members
  WHERE space_id = '11111111-0000-0000-0000-000000000000'
    AND tenant_id = 'cccccccc-0000-0000-0000-000000000000';
ROLLBACK;

-- 5) C has read-only access. Updates affect zero rows, and inserts violate RLS.
BEGIN;
SET local app.tenant_id = 'cccccccc-0000-0000-0000-000000000000';
SELECT 'C select ' AS t, COUNT(*) FROM app.entries;
-- Zero rows (not updated)
UPDATE app.entries SET title = 'Updated by C'
  WHERE id = 'e0000001-0000-0000-0000-000000000000';
-- Error (RLS violation)
INSERT INTO app.entries(id, space_id, title)
  VALUES
  ('e0000003-0000-0000-0000-000000000000', '11111111-0000-0000-0000-000000000000', 'Created by C');
ROLLBACK;

-- 6) D sees nothing (zero spaces, members, and entries).
BEGIN;
SET local app.tenant_id = 'dddddddd-0000-0000-0000-000000000000';
SELECT 'D spaces ' AS t, COUNT(*) FROM app.spaces
UNION ALL
SELECT 'D members ', COUNT(*) FROM app.space_members
UNION ALL
SELECT 'D entries ', COUNT(*) FROM app.entries;
COMMIT;

-- 7) With no tenant set, nothing is visible.
SELECT 'no tenant' AS t, COUNT(*) FROM app.entries;

-- 8) A can delete its own data, but cannot delete data created by B.
BEGIN;
SET local app.tenant_id = 'aaaaaaaa-0000-0000-0000-000000000000';
SELECT 'A before delete ' AS t, title, updated_by_tenant FROM app.entries
  ORDER BY created_at;
-- Zero rows (not deleted)
DELETE FROM app.entries
  WHERE title = 'Created by B';
-- One row (deleted)
DELETE FROM app.entries
  WHERE id = 'e0000001-0000-0000-0000-000000000000';
COMMIT;

-- 9) After A removes C from the space, C can no longer see it.
BEGIN;
SET local app.tenant_id = 'aaaaaaaa-0000-0000-0000-000000000000';
-- One row (updated)
UPDATE app.space_members SET status = 'left', updated_at = NOW()
  WHERE tenant_id = 'cccccccc-0000-0000-0000-000000000000';
COMMIT;

BEGIN;
SET local app.tenant_id = 'cccccccc-0000-0000-0000-000000000000';
SELECT 'C after left' AS t, COUNT(*) FROM app.entries;
COMMIT;

-- 10) The last admin cannot leave (A is currently the only admin).
BEGIN;
SET local app.tenant_id = 'aaaaaaaa-0000-0000-0000-000000000000';
-- Error (the last admin cannot leave)
UPDATE app.space_members SET status = 'left'
  WHERE tenant_id = 'aaaaaaaa-0000-0000-0000-000000000000';
ROLLBACK;

-- 11) Preparation: A creates data, restores C as an editor, and C creates data.
BEGIN;
SET local app.tenant_id = 'aaaaaaaa-0000-0000-0000-000000000000';
INSERT INTO app.entries(id, space_id, title)
  VALUES
  ('e0000004-0000-0000-0000-000000000000', '11111111-0000-0000-0000-000000000000', 'Created by A 2');
-- One row (updated)
UPDATE app.space_members SET ROLE = 'editor', status = 'active', updated_at = NOW()
  WHERE tenant_id = 'cccccccc-0000-0000-0000-000000000000';
COMMIT;

BEGIN;
SET local app.tenant_id = 'cccccccc-0000-0000-0000-000000000000';
INSERT INTO app.entries(id, space_id, title)
  VALUES
  ('e0000005-0000-0000-0000-000000000000', '11111111-0000-0000-0000-000000000000', 'Created by C');
COMMIT;

-- 12) Admin transfer: A makes B an admin and then leaves.
BEGIN;
SET local app.tenant_id = 'aaaaaaaa-0000-0000-0000-000000000000';
-- One row (updated)
UPDATE app.space_members SET ROLE = 'admin', updated_at = NOW()
  WHERE tenant_id = 'bbbbbbbb-0000-0000-0000-000000000000';
-- One row (updated)
UPDATE app.space_members SET status = 'left', updated_at = NOW()
  WHERE tenant_id = 'aaaaaaaa-0000-0000-0000-000000000000';
COMMIT;

-- 13) Delete orphaned data.
BEGIN;
SET local app.tenant_id = 'cccccccc-0000-0000-0000-000000000000';
-- C (editor): Zero rows (not deleted)
DELETE FROM app.entries
  WHERE id = 'e0000004-0000-0000-0000-000000000000';
COMMIT;

BEGIN;
SET local app.tenant_id = 'bbbbbbbb-0000-0000-0000-000000000000';
-- B (admin): Zero rows because creator C is still active (not deleted)
DELETE FROM app.entries
  WHERE id = 'e0000004-0000-0000-0000-000000000000';
-- B (admin): One row because the data is orphaned
DELETE FROM app.entries
  WHERE id = 'e0000004-0000-0000-0000-000000000000';
COMMIT;

RESET ROLE;

\echo '👍 All tests completed successfully.'
