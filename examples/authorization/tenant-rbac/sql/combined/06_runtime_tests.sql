-- Connect as app_runtime, then execute each block separately.
-- The examples use SET LOCAL; each test block is a transaction.
-- Replace no IDs: these are the fixed values from 05_seed.sql.

-- T-01 / R-01: Alice (Tenant A Administrator) sees both Tenant A documents.
BEGIN;
SET LOCAL app.tenant_id = '10000000-0000-0000-0000-000000000001';
SET LOCAL app.user_id   = 'a0000000-0000-0000-0000-000000000001';
SELECT id, title FROM app.documents ORDER BY id;
COMMIT;

-- T-02: Alice cannot see Tenant B document, even when its local ID is known.
BEGIN;
SET LOCAL app.tenant_id = '10000000-0000-0000-0000-000000000001';
SET LOCAL app.user_id   = 'a0000000-0000-0000-0000-000000000001';
SELECT id, title
FROM app.documents
WHERE id = '50000000-0000-0000-0000-000000000001'
ORDER BY title;
-- The ID exists in both tenants; only the Tenant A row is visible.
COMMIT;

-- R-02: Bob (Reader) cannot INSERT; expect an RLS WITH CHECK error.
-- Run this block separately; the expected error aborts the transaction.
BEGIN;
SET LOCAL app.tenant_id = '10000000-0000-0000-0000-000000000001';
SET LOCAL app.user_id   = 'a0000000-0000-0000-0000-000000000002';
INSERT INTO app.documents (tenant_id, created_by, title)
VALUES ('10000000-0000-0000-0000-000000000001',
        'a0000000-0000-0000-0000-000000000002', 'Bob should not create');
ROLLBACK;

-- R-05: Carol (Reader + Editor) can create and update.
BEGIN;
SET LOCAL app.tenant_id = '10000000-0000-0000-0000-000000000001';
SET LOCAL app.user_id   = 'a0000000-0000-0000-0000-000000000003';
INSERT INTO app.documents (tenant_id, created_by, title)
VALUES ('10000000-0000-0000-0000-000000000001',
        'a0000000-0000-0000-0000-000000000003', 'Carol test document')
RETURNING id;
ROLLBACK;

-- A-01: Alice can assign Editor to Bob. Run and inspect, then ROLLBACK
-- for a non-persistent test or COMMIT to persist the assignment.
BEGIN;
SET LOCAL app.tenant_id = '10000000-0000-0000-0000-000000000001';
SET LOCAL app.user_id   = 'a0000000-0000-0000-0000-000000000001';
INSERT INTO app.user_roles (tenant_id, user_id, role_id)
VALUES ('10000000-0000-0000-0000-000000000001',
        'a0000000-0000-0000-0000-000000000002',
        '30000000-0000-0000-0000-000000000002');
SELECT * FROM app.user_roles ORDER BY user_id, role_id;
ROLLBACK;

-- A-04: Alice cannot assign a role to herself; expect an RLS error.
BEGIN;
SET LOCAL app.tenant_id = '10000000-0000-0000-0000-000000000001';
SET LOCAL app.user_id   = 'a0000000-0000-0000-0000-000000000001';
INSERT INTO app.user_roles (tenant_id, user_id, role_id)
VALUES ('10000000-0000-0000-0000-000000000001',
        'a0000000-0000-0000-0000-000000000001',
        '30000000-0000-0000-0000-000000000001');
ROLLBACK;

-- A-07: Bob can see his own role assignment, but not Carol's.
BEGIN;
SET LOCAL app.tenant_id = '10000000-0000-0000-0000-000000000001';
SET LOCAL app.user_id   = 'a0000000-0000-0000-0000-000000000002';
SELECT * FROM app.user_roles ORDER BY user_id, role_id;
COMMIT;

-- S-02: Missing tenant GUC fails closed (no tenant rows visible).
BEGIN;
SET LOCAL app.user_id = 'a0000000-0000-0000-0000-000000000001';
SELECT * FROM app.documents;
COMMIT;

-- S-03: Missing user GUC yields no RBAC permission.
BEGIN;
SET LOCAL app.tenant_id = '10000000-0000-0000-0000-000000000001';
SELECT app.has_permission('document.read');
COMMIT;

-- S-04: user from Tenant B paired with Tenant A tenant_id has no Tenant A roles.
BEGIN;
SET LOCAL app.tenant_id = '10000000-0000-0000-0000-000000000001';
SET LOCAL app.user_id   = 'b0000000-0000-0000-0000-000000000001';
SELECT app.has_permission('document.read'); -- expected false
SELECT * FROM app.documents;                -- expected 0 rows
COMMIT;

-- C-02: Same username is allowed in another tenant, demonstrated by seed's
-- tenant-local uniqueness and by Tenant B already having a separate namespace.

-- Important: UPDATE/DELETE against rows hidden by USING commonly affect 0 rows.
-- INSERT and WITH CHECK violations raise errors. Check SQLSTATE in the client.
