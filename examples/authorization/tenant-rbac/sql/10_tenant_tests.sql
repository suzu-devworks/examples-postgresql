-- Run as app_runtime. Each test context is isolated in its own transaction.
-- Part 1 is tested before applying the Part 2 scripts.

BEGIN;
SET LOCAL app.tenant_id = '00000000-0000-0000-0000-000000000001';
SELECT 'Tenant A sees only its documents' AS test,
       count(*) = 2 AS passed
FROM app.documents;
SELECT 'Tenant B document is invisible' AS test,
       count(*) = 0 AS passed
FROM app.documents
WHERE id = '20000000-0000-0000-0000-000000000001'
  AND tenant_id = '00000000-0000-0000-0000-000000000002';
ROLLBACK;

-- Expected to return zero rows: an UPDATE targeting another tenant's row
-- cannot see that row through RLS.
BEGIN;
SET LOCAL app.tenant_id = '00000000-0000-0000-0000-000000000001';
UPDATE app.documents
SET title = 'Should not update'
WHERE tenant_id = '00000000-0000-0000-0000-000000000002'
  AND id = '20000000-0000-0000-0000-000000000001';
ROLLBACK;

-- Expected RLS error: the inserted tenant_id does not match the context.
-- Run this block separately because the statement error aborts the transaction.
BEGIN;
SET LOCAL app.tenant_id = '00000000-0000-0000-0000-000000000001';
INSERT INTO app.documents (tenant_id, created_by, title)
VALUES ('00000000-0000-0000-0000-000000000002',
        '10000000-0000-0000-0000-000000000001', 'Cross-tenant insert');
ROLLBACK;
