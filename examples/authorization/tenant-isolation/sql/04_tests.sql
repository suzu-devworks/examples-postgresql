-- Run as a superuser in demo_authz_isolation.
-- SET ROLE uses the same privileges and RLS policies as the runtime role.
-- Each check raises an exception on failure. The script passes only if it
-- reaches the end without an uncaught exception.
-- Test numbers correspond to the results table in README.md.

-- Verify tenant isolation and permitted same-tenant operations.
-- The transaction is rolled back so the seed data remains unchanged.
BEGIN;
SET LOCAL ROLE app_runtime;

DO $$
DECLARE
    affected integer;
BEGIN
    -- 1: Without tenant context, SELECT must expose zero documents.
    IF (SELECT count(*) FROM app.documents) <> 0 THEN
        RAISE EXCEPTION '1: Missing tenant context must hide all documents';
    END IF;

    -- 2: With Tenant A selected, exactly Document A must be visible.
    PERFORM set_config('app.tenant_id', '00000000-0000-0000-0000-000000000001', true);
    IF (SELECT count(*) FROM app.documents) <> 1
       OR (SELECT title FROM app.documents) <> 'Document A' THEN
        RAISE EXCEPTION '2: Tenant A must see only its own document';
    END IF;

    -- 3: Tenant A attempting a Tenant B update must affect zero rows.
    UPDATE app.documents SET title = 'Not allowed'
    WHERE tenant_id = '00000000-0000-0000-0000-000000000002';
    GET DIAGNOSTICS affected = ROW_COUNT;
    IF affected <> 0 THEN
        RAISE EXCEPTION '3: Cross-tenant update affected % rows', affected;
    END IF;

    -- 4: Tenant A attempting a Tenant B delete must affect zero rows.
    DELETE FROM app.documents
    WHERE tenant_id = '00000000-0000-0000-0000-000000000002';
    GET DIAGNOSTICS affected = ROW_COUNT;
    IF affected <> 0 THEN
        RAISE EXCEPTION '4: Cross-tenant delete affected % rows', affected;
    END IF;

    -- 5: Tenant A inserting a Tenant B row must receive an RLS error.
    BEGIN
        INSERT INTO app.documents (tenant_id, id, created_by, title)
        VALUES ('00000000-0000-0000-0000-000000000002',
                '20000000-0000-0000-0000-000000000002',
                '10000000-0000-0000-0000-000000000001', 'Not allowed');
        RAISE EXCEPTION '5: Cross-tenant insert unexpectedly succeeded';
    EXCEPTION WHEN insufficient_privilege THEN
        NULL;
    END;

    -- 6: Moving a Tenant A row into Tenant B must receive an RLS error.
    BEGIN
        UPDATE app.documents
        SET tenant_id = '00000000-0000-0000-0000-000000000002';
        RAISE EXCEPTION '6: Cross-tenant move unexpectedly succeeded';
    EXCEPTION WHEN insufficient_privilege THEN
        NULL;
    END;

    -- 7: Referencing a user that exists only in Tenant B must fail the foreign key.
    BEGIN
        INSERT INTO app.documents (tenant_id, id, created_by, title)
        VALUES ('00000000-0000-0000-0000-000000000001',
                '20000000-0000-0000-0000-000000000002',
                '10000000-0000-0000-0000-000000000002', 'Invalid creator');
        RAISE EXCEPTION '7: Cross-tenant foreign key unexpectedly succeeded';
    EXCEPTION WHEN foreign_key_violation THEN
        NULL;
    END;

    -- 8: Same-tenant insert, update, and delete must succeed. Update and
    -- delete must each affect exactly one row.
    INSERT INTO app.documents (tenant_id, id, created_by, title)
    VALUES ('00000000-0000-0000-0000-000000000001',
            '20000000-0000-0000-0000-000000000002',
            '10000000-0000-0000-0000-000000000001', 'Allowed');
    UPDATE app.documents SET title = 'Updated'
    WHERE title = 'Allowed';
    GET DIAGNOSTICS affected = ROW_COUNT;
    IF affected <> 1 THEN
        RAISE EXCEPTION '8: Same-tenant update affected % rows', affected;
    END IF;
    DELETE FROM app.documents WHERE title = 'Updated';
    GET DIAGNOSTICS affected = ROW_COUNT;
    IF affected <> 1 THEN
        RAISE EXCEPTION '8: Same-tenant delete affected % rows', affected;
    END IF;

    -- 9: With Tenant B selected, exactly Document B must be visible.
    PERFORM set_config('app.tenant_id', '00000000-0000-0000-0000-000000000002', true);
    IF (SELECT count(*) FROM app.documents) <> 1
       OR (SELECT title FROM app.documents) <> 'Document B' THEN
        RAISE EXCEPTION '9: Tenant B must see only its own document';
    END IF;

    -- 10: An invalid tenant UUID must fail with invalid_text_representation.
    BEGIN
        PERFORM set_config('app.tenant_id', 'invalid', true);
        PERFORM app.get_current_tenant_id();
        RAISE EXCEPTION '10: Invalid UUID unexpectedly succeeded';
    EXCEPTION WHEN invalid_text_representation THEN
        NULL;
    END;
END;
$$;
ROLLBACK;

-- 11: After ROLLBACK, SET LOCAL tenant context must return to the previous
-- unset state. This check passes only if get_current_tenant_id() returns NULL.
BEGIN;
SET LOCAL ROLE app_runtime;
DO $$
BEGIN
    IF app.get_current_tenant_id() IS NOT NULL THEN
        RAISE EXCEPTION '11: Tenant context remained after rollback';
    END IF;
END;
$$;
COMMIT;

-- Set tenant context locally, then commit to prepare the final cleanup check.
BEGIN;
SET LOCAL ROLE app_runtime;
SET LOCAL app.tenant_id = '00000000-0000-0000-0000-000000000001';
COMMIT;

-- 12: After COMMIT, SET LOCAL tenant context must also be cleared. This
-- check passes only if get_current_tenant_id() returns NULL.
BEGIN;
SET LOCAL ROLE app_runtime;
DO $$
BEGIN
    IF app.get_current_tenant_id() IS NOT NULL THEN
        RAISE EXCEPTION '12: Tenant context remained after commit';
    END IF;
END;
$$;

ROLLBACK;

\echo '👍 All tests completed successfully.'
