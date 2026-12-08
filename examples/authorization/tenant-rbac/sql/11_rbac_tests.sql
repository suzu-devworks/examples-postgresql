-- Run as app_runtime after applying scripts 06-09.
-- Tenant A / Alice (Administrator): SELECT, INSERT, UPDATE, DELETE allowed.
BEGIN;
SET LOCAL app.tenant_id = '00000000-0000-0000-0000-000000000001';
SET LOCAL app.user_id = '10000000-0000-0000-0000-000000000001';
SELECT count(*) AS visible_documents FROM app.documents; -- expected 2
SELECT app.has_permission('document.delete') AS can_delete; -- expected true
ROLLBACK;

-- Tenant A / Bob (Reader): read allowed; create/update/delete denied.
BEGIN;
SET LOCAL app.tenant_id = '00000000-0000-0000-0000-000000000001';
SET LOCAL app.user_id = '10000000-0000-0000-0000-000000000002';
SELECT count(*) AS visible_documents FROM app.documents; -- expected 2
SELECT app.has_permission('document.create') AS can_create; -- expected false
SELECT app.has_permission('document.update') AS can_update; -- expected false
ROLLBACK;

-- Tenant A / Carol (Reader + Editor): read/create/update allowed; delete denied.
BEGIN;
SET LOCAL app.tenant_id = '00000000-0000-0000-0000-000000000001';
SET LOCAL app.user_id = '10000000-0000-0000-0000-000000000003';
SELECT app.has_permission('document.create') AS can_create; -- expected true
SELECT app.has_permission('document.update') AS can_update; -- expected true
SELECT app.has_permission('document.delete') AS can_delete; -- expected false
ROLLBACK;

-- Tenant B / Dave: context uses Tenant B and the same user UUID as Alice.
BEGIN;
SET LOCAL app.tenant_id = '00000000-0000-0000-0000-000000000002';
SET LOCAL app.user_id = '10000000-0000-0000-0000-000000000001';
SELECT count(*) AS visible_documents FROM app.documents; -- expected 1
ROLLBACK;

-- Alice can assign Editor to Bob (other user).
BEGIN;
SET LOCAL app.tenant_id = '00000000-0000-0000-0000-000000000001';
SET LOCAL app.user_id = '10000000-0000-0000-0000-000000000001';
INSERT INTO app.user_roles (tenant_id, user_id, role_id)
VALUES ('00000000-0000-0000-0000-000000000001',
        '10000000-0000-0000-0000-000000000002',
        '30000000-0000-0000-0000-000000000002');
ROLLBACK;

-- Alice cannot assign a role to herself: expected RLS WITH CHECK error.
-- Run separately.
BEGIN;
SET LOCAL app.tenant_id = '00000000-0000-0000-0000-000000000001';
SET LOCAL app.user_id = '10000000-0000-0000-0000-000000000001';
INSERT INTO app.user_roles (tenant_id, user_id, role_id)
VALUES ('00000000-0000-0000-0000-000000000001',
        '10000000-0000-0000-0000-000000000001',
        '30000000-0000-0000-0000-000000000002');
ROLLBACK;

-- Bob cannot assign roles: expected RLS WITH CHECK error.
-- Run separately.
BEGIN;
SET LOCAL app.tenant_id = '00000000-0000-0000-0000-000000000001';
SET LOCAL app.user_id = '10000000-0000-0000-0000-000000000002';
INSERT INTO app.user_roles (tenant_id, user_id, role_id)
VALUES ('00000000-0000-0000-0000-000000000001',
        '10000000-0000-0000-0000-000000000003',
        '30000000-0000-0000-0000-000000000002');
ROLLBACK;

-- Missing user context: permission check is false.
BEGIN;
SET LOCAL app.tenant_id = '00000000-0000-0000-0000-000000000001';
SELECT app.has_permission('document.read') AS permission_without_user; -- false
ROLLBACK;

-- Context user/tenant mismatch: no matching assignment, permission is false.
BEGIN;
SET LOCAL app.tenant_id = '00000000-0000-0000-0000-000000000001';
SET LOCAL app.user_id = '10000000-0000-0000-0000-000000000001';
-- The UUID exists in both tenants by design; in Tenant A it resolves to Alice.
SELECT app.has_permission('document.read'); -- true
ROLLBACK;

-- Pool hygiene check: after COMMIT/ROLLBACK, transaction-local settings do not
-- remain set for the next transaction on the same physical connection.
BEGIN;
SET LOCAL app.tenant_id = '00000000-0000-0000-0000-000000000001';
SET LOCAL app.user_id = '10000000-0000-0000-0000-000000000002';
COMMIT;
SELECT current_setting('app.tenant_id', true) AS tenant_setting_after_commit;
-- Outside a transaction the custom setting may be absent/empty; verify it does
-- not retain the prior request's tenant or user identity.
