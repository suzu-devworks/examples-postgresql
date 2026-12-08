-- Run as a superuser with psql -v ON_ERROR_STOP=1.
-- SET ROLE uses the same privileges and RLS policies as the runtime role.
BEGIN;
SET LOCAL ROLE tenant_isolation_runtime;

DO $$
DECLARE
    affected integer;
BEGIN
    IF (SELECT count(*) FROM tenant_isolation.documents) <> 0 THEN
        RAISE EXCEPTION 'Missing tenant context must hide all documents';
    END IF;

    PERFORM set_config('app.tenant_id', '00000000-0000-0000-0000-000000000001', true);
    IF (SELECT count(*) FROM tenant_isolation.documents) <> 1
       OR (SELECT title FROM tenant_isolation.documents) <> 'Document A' THEN
        RAISE EXCEPTION 'Tenant A must see only its own document';
    END IF;

    UPDATE tenant_isolation.documents SET title = 'Not allowed'
    WHERE tenant_id = '00000000-0000-0000-0000-000000000002';
    GET DIAGNOSTICS affected = ROW_COUNT;
    IF affected <> 0 THEN
        RAISE EXCEPTION 'Cross-tenant update affected % rows', affected;
    END IF;

    DELETE FROM tenant_isolation.documents
    WHERE tenant_id = '00000000-0000-0000-0000-000000000002';
    GET DIAGNOSTICS affected = ROW_COUNT;
    IF affected <> 0 THEN
        RAISE EXCEPTION 'Cross-tenant delete affected % rows', affected;
    END IF;

    BEGIN
        INSERT INTO tenant_isolation.documents (tenant_id, id, created_by, title)
        VALUES ('00000000-0000-0000-0000-000000000002',
                '20000000-0000-0000-0000-000000000002',
                '10000000-0000-0000-0000-000000000001', 'Not allowed');
        RAISE EXCEPTION 'Cross-tenant insert unexpectedly succeeded';
    EXCEPTION WHEN insufficient_privilege THEN
        NULL;
    END;

    BEGIN
        UPDATE tenant_isolation.documents
        SET tenant_id = '00000000-0000-0000-0000-000000000002';
        RAISE EXCEPTION 'Cross-tenant move unexpectedly succeeded';
    EXCEPTION WHEN insufficient_privilege THEN
        NULL;
    END;

    BEGIN
        INSERT INTO tenant_isolation.documents (tenant_id, id, created_by, title)
        VALUES ('00000000-0000-0000-0000-000000000001',
                '20000000-0000-0000-0000-000000000002',
                '10000000-0000-0000-0000-000000000002', 'Invalid creator');
        RAISE EXCEPTION 'Cross-tenant foreign key unexpectedly succeeded';
    EXCEPTION WHEN foreign_key_violation THEN
        NULL;
    END;

    INSERT INTO tenant_isolation.documents (tenant_id, id, created_by, title)
    VALUES ('00000000-0000-0000-0000-000000000001',
            '20000000-0000-0000-0000-000000000002',
            '10000000-0000-0000-0000-000000000001', 'Allowed');
    UPDATE tenant_isolation.documents SET title = 'Updated'
    WHERE title = 'Allowed';
    GET DIAGNOSTICS affected = ROW_COUNT;
    IF affected <> 1 THEN
        RAISE EXCEPTION 'Same-tenant update affected % rows', affected;
    END IF;
    DELETE FROM tenant_isolation.documents WHERE title = 'Updated';
    GET DIAGNOSTICS affected = ROW_COUNT;
    IF affected <> 1 THEN
        RAISE EXCEPTION 'Same-tenant delete affected % rows', affected;
    END IF;

    PERFORM set_config('app.tenant_id', '00000000-0000-0000-0000-000000000002', true);
    IF (SELECT count(*) FROM tenant_isolation.documents) <> 1
       OR (SELECT title FROM tenant_isolation.documents) <> 'Document B' THEN
        RAISE EXCEPTION 'Tenant B must see only its own document';
    END IF;

    BEGIN
        PERFORM set_config('app.tenant_id', 'invalid', true);
        PERFORM tenant_isolation.current_tenant_id();
        RAISE EXCEPTION 'Invalid UUID unexpectedly succeeded';
    EXCEPTION WHEN invalid_text_representation THEN
        NULL;
    END;
END;
$$;
ROLLBACK;

BEGIN;
SET LOCAL ROLE tenant_isolation_runtime;
DO $$
BEGIN
    IF tenant_isolation.current_tenant_id() IS NOT NULL THEN
        RAISE EXCEPTION 'Tenant context remained after rollback';
    END IF;
END;
$$;
COMMIT;

BEGIN;
SET LOCAL ROLE tenant_isolation_runtime;
SET LOCAL app.tenant_id = '00000000-0000-0000-0000-000000000001';
COMMIT;

BEGIN;
SET LOCAL ROLE tenant_isolation_runtime;
DO $$
BEGIN
    IF tenant_isolation.current_tenant_id() IS NOT NULL THEN
        RAISE EXCEPTION 'Tenant context remained after commit';
    END IF;
END;
$$;
ROLLBACK;
