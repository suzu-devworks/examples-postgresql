-- Run as app_runtime with tenant/user context set. Use representative data.
BEGIN;
SET LOCAL app.tenant_id = '00000000-0000-0000-0000-000000000001';
SET LOCAL app.user_id = '10000000-0000-0000-0000-000000000001';

EXPLAIN (ANALYZE, BUFFERS, VERBOSE)
SELECT id, title
FROM app.documents
WHERE tenant_id = app.current_tenant_id();

EXPLAIN (ANALYZE, BUFFERS, VERBOSE)
SELECT app.has_permission('document.update');

-- Candidate index checks. Existing PKs support the main lookup directions.
-- Keep reverse indexes only when measured plans/workloads justify them.
-- CREATE INDEX ix_user_roles_role_id ON app.user_roles (role_id, user_id);
-- CREATE INDEX ix_role_permissions_permission_id
--     ON app.role_permissions (permission_id, role_id);

-- For modifying statements, wrap EXPLAIN ANALYZE in a transaction and roll back:
EXPLAIN (ANALYZE, BUFFERS, VERBOSE)
UPDATE app.documents
SET title = title
WHERE tenant_id = app.current_tenant_id()
  AND id = '20000000-0000-0000-0000-000000000001';

ROLLBACK;
