-- Run as a superuser in demo_authz_isolation with psql -v ON_ERROR_STOP=1.
-- SET ROLE uses the same privileges and RLS policies as the runtime role.
-- Each check raises an exception on failure. The script passes only if it
-- reaches the end without an uncaught exception.

-- Verify tenant isolation and permitted same-tenant operations.
-- The transaction is rolled back so the seed data remains unchanged.
BEGIN;
SET LOCAL ROLE app_runtime;

DO $$
DECLARE
    affected integer;
BEGIN
    -- Without tenant context: SELECT must expose zero documents.
    IF (SELECT count(*) FROM app.documents) <> 0 THEN
        RAISE EXCEPTION 'Missing tenant context must hide all documents';
    END IF;

    -- With Tenant A selected: exactly Document A must be visible.
    PERFORM set_config('app.tenant_id', '00000000-0000-0000-0000-000000000001', true);
    IF (SELECT count(*) FROM app.documents) <> 1
       OR (SELECT title FROM app.documents) <> 'Document A' THEN
        RAISE EXCEPTION 'Tenant A must see only its own document';
    END IF;

    -- Tenant A attempting a Tenant B update: RLS must affect zero rows.
    UPDATE app.documents SET title = 'Not allowed'
    WHERE tenant_id = '00000000-0000-0000-0000-000000000002';
    GET DIAGNOSTICS affected = ROW_COUNT;
    IF affected <> 0 THEN
        RAISE EXCEPTION 'Cross-tenant update affected % rows', affected;
    END IF;

    -- Tenant A attempting a Tenant B delete: RLS must affect zero rows.
    DELETE FROM app.documents
    WHERE tenant_id = '00000000-0000-0000-0000-000000000002';
    GET DIAGNOSTICS affected = ROW_COUNT;
    IF affected <> 0 THEN
        RAISE EXCEPTION 'Cross-tenant delete affected % rows', affected;
    END IF;

    -- Tenant A inserting a Tenant B row: RLS must reject it.
    BEGIN
        INSERT INTO app.documents (tenant_id, id, created_by, title)
        VALUES ('00000000-0000-0000-0000-000000000002',
                '20000000-0000-0000-0000-000000000002',
                '10000000-0000-0000-0000-000000000001', 'Not allowed');
        RAISE EXCEPTION 'Cross-tenant insert unexpectedly succeeded';
    EXCEPTION WHEN insufficient_privilege THEN
        NULL;
    END;

    -- Changing a Tenant A row into a Tenant B row: RLS must reject it.
    BEGIN
        UPDATE app.documents
        SET tenant_id = '00000000-0000-0000-0000-000000000002';
        RAISE EXCEPTION 'Cross-tenant move unexpectedly succeeded';
    EXCEPTION WHEN insufficient_privilege THEN
        NULL;
    END;

    -- Referencing a user that exists only in Tenant B: the foreign key must fail.
    BEGIN
        INSERT INTO app.documents (tenant_id, id, created_by, title)
        VALUES ('00000000-0000-0000-0000-000000000001',
                '20000000-0000-0000-0000-000000000002',
                '10000000-0000-0000-0000-000000000002', 'Invalid creator');
        RAISE EXCEPTION 'Cross-tenant foreign key unexpectedly succeeded';
    EXCEPTION WHEN foreign_key_violation THEN
        NULL;
    END;

    -- Same-tenant insert, update, and delete: update and delete must each
    -- affect exactly one row, with every operation succeeding.
    INSERT INTO app.documents (tenant_id, id, created_by, title)
    VALUES ('00000000-0000-0000-0000-000000000001',
            '20000000-0000-0000-0000-000000000002',
            '10000000-0000-0000-0000-000000000001', 'Allowed');
    UPDATE app.documents SET title = 'Updated'
    WHERE title = 'Allowed';
    GET DIAGNOSTICS affected = ROW_COUNT;
    IF affected <> 1 THEN
        RAISE EXCEPTION 'Same-tenant update affected % rows', affected;
    END IF;
    DELETE FROM app.documents WHERE title = 'Updated';
    GET DIAGNOSTICS affected = ROW_COUNT;
    IF affected <> 1 THEN
        RAISE EXCEPTION 'Same-tenant delete affected % rows', affected;
    END IF;

    -- With Tenant B selected: exactly Document B must be visible.
    PERFORM set_config('app.tenant_id', '00000000-0000-0000-0000-000000000002', true);
    IF (SELECT count(*) FROM app.documents) <> 1
       OR (SELECT title FROM app.documents) <> 'Document B' THEN
        RAISE EXCEPTION 'Tenant B must see only its own document';
    END IF;

    -- Invalid tenant UUID: conversion must fail with invalid_text_representation.
    BEGIN
        PERFORM set_config('app.tenant_id', 'invalid', true);
        PERFORM app.current_tenant_id();
        RAISE EXCEPTION 'Invalid UUID unexpectedly succeeded';
    EXCEPTION WHEN invalid_text_representation THEN
        NULL;
    END;
END;
$$;
ROLLBACK;

-- After ROLLBACK, SET LOCAL tenant context must return to the previous unset
-- state. This check passes only if current_tenant_id() returns NULL.
BEGIN;
SET LOCAL ROLE app_runtime;
DO $$
BEGIN
    IF app.current_tenant_id() IS NOT NULL THEN
        RAISE EXCEPTION 'Tenant context remained after rollback';
    END IF;
END;
$$;
COMMIT;

-- Set tenant context locally, then commit to prepare the final cleanup check.
BEGIN;
SET LOCAL ROLE app_runtime;
SET LOCAL app.tenant_id = '00000000-0000-0000-0000-000000000001';
COMMIT;

-- After COMMIT, SET LOCAL tenant context must also be cleared. This check
-- passes only if current_tenant_id() returns NULL.
BEGIN;
SET LOCAL ROLE app_runtime;
DO $$
BEGIN
    IF app.current_tenant_id() IS NOT NULL THEN
        RAISE EXCEPTION 'Tenant context remained after commit';
    END IF;
END;
$$;
ROLLBACK;
