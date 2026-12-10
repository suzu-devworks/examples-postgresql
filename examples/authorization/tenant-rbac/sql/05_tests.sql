-- Run as a database administrator after 04_seed.sql with
-- psql -v ON_ERROR_STOP=1.
-- Each block uses app_runtime for the duration of one transaction. The
-- script succeeds only when every assertion completes without an exception.
\set ON_ERROR_STOP on

-- 1: Tenant and user context are both required.
BEGIN;
SET LOCAL ROLE app_runtime;

DO $assert_missing_context$
BEGIN
    IF (SELECT count(*) FROM app.documents) <> 0 THEN
        RAISE EXCEPTION 'Missing contexts must hide all documents';
    END IF;

    IF app.has_permission('document.read') THEN
        RAISE EXCEPTION 'Missing contexts must not grant document.read';
    END IF;

    PERFORM set_config(
        'app.user_id',
        '10000000-0000-0000-0000-000000000001',
        true
    );
    IF (SELECT count(*) FROM app.documents) <> 0
       OR app.has_permission('document.read') THEN
        RAISE EXCEPTION 'Missing tenant context must fail closed';
    END IF;
END;
$assert_missing_context$;

ROLLBACK;

-- 2: Alice (admin) has every sample permission inside Tenant A.
BEGIN;
SET LOCAL ROLE app_runtime;
SET LOCAL app.tenant_id = '00000000-0000-0000-0000-000000000001';
SET LOCAL app.user_id = '10000000-0000-0000-0000-000000000001';

DO $assert_admin$
DECLARE
    v_document_id uuid;
    v_affected integer;
BEGIN
    IF (SELECT count(*) FROM app.documents) <> 1 THEN
        RAISE EXCEPTION 'Admin must see the Tenant A document';
    END IF;

    IF NOT app.has_permission('document.delete')
       OR NOT app.has_permission('user.role.assign') THEN
        RAISE EXCEPTION 'Admin must have every sample permission';
    END IF;

    IF app.has_permission('undefined.permission') THEN
        RAISE EXCEPTION 'Undefined permission must be false';
    END IF;

    IF (SELECT count(*) FROM app.users) <> 4 THEN
        RAISE EXCEPTION 'Admin must see all Tenant A users';
    END IF;

    IF (SELECT count(*) FROM app.user_roles) <> 4 THEN
        RAISE EXCEPTION 'Admin must see all Tenant A role assignments';
    END IF;

    INSERT INTO app.documents (tenant_id, id, created_by, title)
    VALUES (app.get_current_tenant_id(),
            '20000000-0000-0000-0000-000000000002',
            '10000000-0000-0000-0000-000000000002',
            'Admin document for another owner')
    RETURNING id INTO v_document_id;

    UPDATE app.documents
    SET title = 'Admin updated document'
    WHERE id = v_document_id;
    GET DIAGNOSTICS v_affected = ROW_COUNT;
    IF v_affected <> 1 THEN
        RAISE EXCEPTION 'Admin update affected % rows', v_affected;
    END IF;

    DELETE FROM app.documents WHERE id = v_document_id;
    GET DIAGNOSTICS v_affected = ROW_COUNT;
    IF v_affected <> 1 THEN
        RAISE EXCEPTION 'Admin delete affected % rows', v_affected;
    END IF;

    -- The tenant boundary still hides Tenant B even for an admin in Tenant A.
    IF (SELECT count(*) FROM app.documents
        WHERE tenant_id = '00000000-0000-0000-0000-000000000002') <> 0 THEN
        RAISE EXCEPTION 'Admin must not see another tenant';
    END IF;
END;
$assert_admin$;

ROLLBACK;

-- 3: Bob (reader) can read every Tenant A document and use owner access only
-- for his own documents.
BEGIN;
SET LOCAL ROLE app_runtime;
SET LOCAL app.tenant_id = '00000000-0000-0000-0000-000000000001';
SET LOCAL app.user_id = '10000000-0000-0000-0000-000000000002';

DO $assert_reader$
DECLARE
    v_document_id uuid;
    v_affected integer;
BEGIN
    IF (SELECT count(*) FROM app.documents) <> 1
       OR app.has_permission('document.create')
       OR app.has_permission('document.update')
       OR app.has_permission('document.delete') THEN
        RAISE EXCEPTION 'reader document permissions are incorrect';
    END IF;

    IF (SELECT count(*) FROM app.user_roles) <> 1 THEN
        RAISE EXCEPTION 'reader must see only his own role assignment';
    END IF;

    -- user.read is not part of reader, including for the acting user's row.
    IF (SELECT count(*) FROM app.users) <> 0 THEN
        RAISE EXCEPTION 'reader must not see users without user.read';
    END IF;

    INSERT INTO app.documents (tenant_id, id, created_by, title)
    VALUES (app.get_current_tenant_id(),
            '20000000-0000-0000-0000-000000000003',
            app.get_current_user_id(),
            'reader document')
    RETURNING id INTO v_document_id;

    IF (SELECT count(*) FROM app.documents) <> 2 THEN
        RAISE EXCEPTION 'reader must see RBAC and owned documents';
    END IF;

    UPDATE app.documents SET title = 'reader update'
    WHERE id = v_document_id;
    GET DIAGNOSTICS v_affected = ROW_COUNT;
    IF v_affected <> 1 THEN
        RAISE EXCEPTION 'reader update on owned row affected % rows', v_affected;
    END IF;

    BEGIN
        UPDATE app.documents
        SET created_by = '10000000-0000-0000-0000-000000000001'
        WHERE id = v_document_id;
        RAISE EXCEPTION 'reader ownership transfer unexpectedly succeeded';
    EXCEPTION WHEN insufficient_privilege THEN
        NULL;
    END;

    UPDATE app.documents
    SET title = 'reader update of another owner'
    WHERE tenant_id = '00000000-0000-0000-0000-000000000001'
      AND id = '20000000-0000-0000-0000-000000000001'
      AND created_by = '10000000-0000-0000-0000-000000000001';
    GET DIAGNOSTICS v_affected = ROW_COUNT;
    IF v_affected <> 0 THEN
        RAISE EXCEPTION 'reader update of another owner affected % rows', v_affected;
    END IF;

    DELETE FROM app.documents WHERE id = v_document_id;
    GET DIAGNOSTICS v_affected = ROW_COUNT;
    IF v_affected <> 1 THEN
        RAISE EXCEPTION 'reader delete on owned row affected % rows', v_affected;
    END IF;

    DELETE FROM app.documents
    WHERE id = '20000000-0000-0000-0000-000000000001'
      AND created_by = '10000000-0000-0000-0000-000000000001';
    GET DIAGNOSTICS v_affected = ROW_COUNT;
    IF v_affected <> 0 THEN
        RAISE EXCEPTION 'reader delete of another owner affected % rows', v_affected;
    END IF;

    BEGIN
        INSERT INTO app.documents (tenant_id, id, created_by, title)
        VALUES (app.get_current_tenant_id(),
                '20000000-0000-0000-0000-000000000005',
                '10000000-0000-0000-0000-000000000001',
                'reader cannot create for another owner');
        RAISE EXCEPTION 'reader cross-owner insert unexpectedly succeeded';
    EXCEPTION WHEN insufficient_privilege THEN
        NULL;
    END;

    BEGIN
        INSERT INTO app.user_roles (tenant_id, user_id, role_id)
        VALUES (app.get_current_tenant_id(),
                '10000000-0000-0000-0000-000000000003',
                '30000000-0000-0000-0000-000000000003');
        RAISE EXCEPTION 'reader role assignment unexpectedly succeeded';
    EXCEPTION WHEN insufficient_privilege THEN
        NULL;
    END;
END;
$assert_reader$;

ROLLBACK;

-- 4: Carol (reader + editor) can use RBAC for all read/create/update operations
-- and owner access for deleting her own documents.
BEGIN;
SET LOCAL ROLE app_runtime;
SET LOCAL app.tenant_id = '00000000-0000-0000-0000-000000000001';
SET LOCAL app.user_id = '10000000-0000-0000-0000-000000000003';

DO $assert_editor$
DECLARE
    v_document_id uuid;
    v_affected integer;
BEGIN
    IF NOT app.has_permission('document.read')
       OR NOT app.has_permission('document.create')
       OR NOT app.has_permission('document.update')
       OR app.has_permission('document.delete') THEN
        RAISE EXCEPTION 'editor permissions are incorrect';
    END IF;

    IF (SELECT count(*) FROM app.user_roles) <> 2 THEN
        RAISE EXCEPTION 'editor must see her two own assignments';
    END IF;

    INSERT INTO app.documents (tenant_id, id, created_by, title)
    VALUES (app.get_current_tenant_id(),
            '20000000-0000-0000-0000-000000000004',
            app.get_current_user_id(),
            'editor document')
    RETURNING id INTO v_document_id;

    UPDATE app.documents
    SET title = 'editor updated document'
    WHERE id = v_document_id;
    GET DIAGNOSTICS v_affected = ROW_COUNT;
    IF v_affected <> 1 THEN
        RAISE EXCEPTION 'editor update affected % rows', v_affected;
    END IF;

    DELETE FROM app.documents WHERE id = v_document_id;
    GET DIAGNOSTICS v_affected = ROW_COUNT;
    IF v_affected <> 1 THEN
        RAISE EXCEPTION 'editor delete on owned row affected % rows', v_affected;
    END IF;

    DELETE FROM app.documents
    WHERE id = '20000000-0000-0000-0000-000000000001'
      AND created_by = '10000000-0000-0000-0000-000000000001';
    GET DIAGNOSTICS v_affected = ROW_COUNT;
    IF v_affected <> 0 THEN
        RAISE EXCEPTION 'editor delete of another owner affected % rows', v_affected;
    END IF;
END;
$assert_editor$;

ROLLBACK;

-- 5: Eve has no role assignment, but can perform all CRUD operations on a
-- document she owns. Owner access does not expose another user's documents.
BEGIN;
SET LOCAL ROLE app_runtime;
SET LOCAL app.tenant_id = '00000000-0000-0000-0000-000000000001';
SET LOCAL app.user_id = '10000000-0000-0000-0000-000000000004';

DO $assert_owner$
DECLARE
    v_document_id uuid;
    v_affected integer;
BEGIN
    IF app.has_permission('document.read')
       OR app.has_permission('document.create')
       OR app.has_permission('document.update')
       OR app.has_permission('document.delete')
       OR (SELECT count(*) FROM app.user_roles) <> 0
       OR (SELECT count(*) FROM app.documents) <> 0 THEN
        RAISE EXCEPTION 'Unassigned user must have no RBAC access';
    END IF;

    INSERT INTO app.documents (tenant_id, id, created_by, title)
    VALUES (app.get_current_tenant_id(),
            '20000000-0000-0000-0000-000000000006',
            app.get_current_user_id(),
            'Owner document')
    RETURNING id INTO v_document_id;

    IF (SELECT count(*) FROM app.documents) <> 1
       OR (SELECT created_by FROM app.documents WHERE id = v_document_id)
          <> app.get_current_user_id() THEN
        RAISE EXCEPTION 'Owner must see only her own document';
    END IF;

    BEGIN
        INSERT INTO app.documents (tenant_id, id, created_by, title)
        VALUES (app.get_current_tenant_id(),
                '20000000-0000-0000-0000-000000000007',
                '10000000-0000-0000-0000-000000000001',
                'Not owned');
        RAISE EXCEPTION 'Owner created a document for another user';
    EXCEPTION WHEN insufficient_privilege THEN
        NULL;
    END;

    UPDATE app.documents
    SET title = 'Owner updated document'
    WHERE id = v_document_id;
    GET DIAGNOSTICS v_affected = ROW_COUNT;
    IF v_affected <> 1 THEN
        RAISE EXCEPTION 'Owner update affected % rows', v_affected;
    END IF;

    BEGIN
        UPDATE app.documents
        SET created_by = '10000000-0000-0000-0000-000000000001'
        WHERE id = v_document_id;
        RAISE EXCEPTION 'Owner transfer unexpectedly succeeded';
    EXCEPTION WHEN insufficient_privilege THEN
        NULL;
    END;

    DELETE FROM app.documents
    WHERE id = '20000000-0000-0000-0000-000000000001';
    GET DIAGNOSTICS v_affected = ROW_COUNT;
    IF v_affected <> 0 THEN
        RAISE EXCEPTION 'Owner delete of another user affected % rows', v_affected;
    END IF;

    DELETE FROM app.documents WHERE id = v_document_id;
    GET DIAGNOSTICS v_affected = ROW_COUNT;
    IF v_affected <> 1 THEN
        RAISE EXCEPTION 'Owner delete affected % rows', v_affected;
    END IF;
END;
$assert_owner$;

ROLLBACK;

-- 6: Role assignment is insert/delete only and excludes self-assignment.
BEGIN;
SET LOCAL ROLE app_runtime;
SET LOCAL app.tenant_id = '00000000-0000-0000-0000-000000000001';
SET LOCAL app.user_id = '10000000-0000-0000-0000-000000000001';

DO $assert_assignment$
DECLARE
    v_affected integer;
BEGIN
    INSERT INTO app.user_roles (tenant_id, user_id, role_id)
    VALUES (app.get_current_tenant_id(),
            '10000000-0000-0000-0000-000000000002',
            '30000000-0000-0000-0000-000000000002');

    INSERT INTO app.user_roles (tenant_id, user_id, role_id)
    VALUES (app.get_current_tenant_id(),
            '10000000-0000-0000-0000-000000000002',
            '30000000-0000-0000-0000-000000000003');

    DELETE FROM app.user_roles
    WHERE tenant_id = app.get_current_tenant_id()
      AND user_id = '10000000-0000-0000-0000-000000000002'
      AND role_id = '30000000-0000-0000-0000-000000000002';
    GET DIAGNOSTICS v_affected = ROW_COUNT;
    IF v_affected <> 1 THEN
        RAISE EXCEPTION 'Admin role removal affected % rows', v_affected;
    END IF;

    DELETE FROM app.user_roles
    WHERE tenant_id = app.get_current_tenant_id()
      AND user_id = '10000000-0000-0000-0000-000000000002'
      AND role_id = '30000000-0000-0000-0000-000000000003';
    GET DIAGNOSTICS v_affected = ROW_COUNT;
    IF v_affected <> 1 THEN
        RAISE EXCEPTION 'Admin role removal affected % rows', v_affected;
    END IF;

    BEGIN
        INSERT INTO app.user_roles (tenant_id, user_id, role_id)
        VALUES (app.get_current_tenant_id(), app.get_current_user_id(),
                '30000000-0000-0000-0000-000000000002');
        RAISE EXCEPTION 'Self-assignment unexpectedly succeeded';
    EXCEPTION WHEN insufficient_privilege THEN
        NULL;
    END;

    DELETE FROM app.user_roles
    WHERE tenant_id = app.get_current_tenant_id()
      AND user_id = app.get_current_user_id()
      AND role_id = '30000000-0000-0000-0000-000000000003';
    GET DIAGNOSTICS v_affected = ROW_COUNT;
    IF v_affected <> 0 THEN
        RAISE EXCEPTION 'Self-removal affected % rows', v_affected;
    END IF;

    BEGIN
        UPDATE app.user_roles
        SET role_id = '30000000-0000-0000-0000-000000000002'
        WHERE user_id = '10000000-0000-0000-0000-000000000002';
        RAISE EXCEPTION 'user_roles UPDATE unexpectedly succeeded';
    EXCEPTION WHEN insufficient_privilege THEN
        NULL;
    END;
END;
$assert_assignment$;

ROLLBACK;

-- 7: An invalid or mismatched user context fails closed.
BEGIN;
SET LOCAL ROLE app_runtime;
SET LOCAL app.tenant_id = '00000000-0000-0000-0000-000000000001';

DO $assert_context_errors$
BEGIN
    IF app.has_permission('document.read')
       OR (SELECT count(*) FROM app.documents) <> 0 THEN
        RAISE EXCEPTION 'Missing user context must fail closed';
    END IF;

    BEGIN
        PERFORM set_config('app.user_id', 'invalid', true);
        PERFORM app.get_current_user_id();
        RAISE EXCEPTION 'Invalid UUID unexpectedly succeeded';
    EXCEPTION WHEN invalid_text_representation THEN
        NULL;
    END;

    PERFORM set_config(
        'app.user_id',
        '90000000-0000-0000-0000-000000000001',
        true
    );
    IF app.has_permission('document.read')
       OR (SELECT count(*) FROM app.documents) <> 0 THEN
        RAISE EXCEPTION 'Unknown user context must fail closed';
    END IF;
END;
$assert_context_errors$;

ROLLBACK;

-- 8: SET LOCAL context is cleared after ROLLBACK.
BEGIN;
SET LOCAL ROLE app_runtime;
SET LOCAL app.tenant_id = '00000000-0000-0000-0000-000000000001';
SET LOCAL app.user_id = '10000000-0000-0000-0000-000000000001';
ROLLBACK;

BEGIN;
SET LOCAL ROLE app_runtime;
DO $assert_context_cleanup$
BEGIN
    IF app.get_current_tenant_id() IS NOT NULL
       OR app.get_current_user_id() IS NOT NULL THEN
        RAISE EXCEPTION 'Transaction-local context remained after ROLLBACK';
    END IF;
END;
$assert_context_cleanup$;
ROLLBACK;

-- 9: SET LOCAL context is cleared after COMMIT.
BEGIN;
SET LOCAL ROLE app_runtime;
SET LOCAL app.tenant_id = '00000000-0000-0000-0000-000000000001';
SET LOCAL app.user_id = '10000000-0000-0000-0000-000000000001';
COMMIT;

BEGIN;
SET LOCAL ROLE app_runtime;
DO $assert_commit_cleanup$
BEGIN
    IF app.get_current_tenant_id() IS NOT NULL
       OR app.get_current_user_id() IS NOT NULL THEN
        RAISE EXCEPTION 'Transaction-local context remained after COMMIT';
    END IF;
END;
$assert_commit_cleanup$;
ROLLBACK;
