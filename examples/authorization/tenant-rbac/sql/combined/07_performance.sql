-- Connect as app_runtime.
-- Run each EXPLAIN in a transaction with the intended tenant/user context.

BEGIN;
SET LOCAL app.tenant_id = '10000000-0000-0000-0000-000000000001';
SET LOCAL app.user_id   = 'a0000000-0000-0000-0000-000000000001';

EXPLAIN (ANALYZE, BUFFERS, VERBOSE)
SELECT *
FROM app.documents
ORDER BY id;

-- Compare permission existence with a count-based form.
EXPLAIN (ANALYZE, BUFFERS, VERBOSE)
SELECT EXISTS
(
    SELECT 1
    FROM app.user_roles AS ur
    JOIN app.role_permissions AS rp ON rp.role_id = ur.role_id
    JOIN app.permissions AS p ON p.id = rp.permission_id
    WHERE ur.tenant_id = app.current_tenant_id()
      AND ur.user_id = app.current_user_id()
      AND p.name = 'document.read'
);

EXPLAIN (ANALYZE, BUFFERS, VERBOSE)
SELECT COUNT(*) > 0
FROM app.user_roles AS ur
JOIN app.role_permissions AS rp ON rp.role_id = ur.role_id
JOIN app.permissions AS p ON p.id = rp.permission_id
WHERE ur.tenant_id = app.current_tenant_id()
  AND ur.user_id = app.current_user_id()
  AND p.name = 'document.read';

ROLLBACK;

-- Review whether the reverse-lookup indexes are useful for actual queries.
-- The primary keys already support:
--   user_roles (tenant_id, user_id, role_id)
--   role_permissions (role_id, permission_id)
-- Do not retain extra indexes solely because they might be useful.
--
-- For write-query EXPLAIN ANALYZE experiments, use a transaction and ROLLBACK.
