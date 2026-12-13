-- Run as a superuser in demo_authz_shared with
-- psql -v ON_ERROR_STOP=1.
-- SET ROLE uses the same privileges and RLS policies as the runtime role.
-- Test numbers correspond to the results table in README.md.
\set ON_ERROR_STOP on

BEGIN;
SET LOCAL ROLE app_runtime;

DO $$
DECLARE
    v_affected integer;
BEGIN
    -- 1: The owner can manage its documents and share settings.
    PERFORM set_config(
        'app.tenant_id',
        '00000000-0000-0000-0000-000000000001',
        true
    );

    INSERT INTO app.documents (tenant_id, id, created_by, title)
    VALUES (
        app.get_current_tenant_id(),
        '20000000-0000-0000-0000-000000000099',
        '10000000-0000-0000-0000-000000000001',
        'Owner test document'
    );

    UPDATE app.documents
    SET title = 'Owner updated document'
    WHERE tenant_id = app.get_current_tenant_id()
      AND id = '20000000-0000-0000-0000-000000000099';
    GET DIAGNOSTICS v_affected = ROW_COUNT;
    IF v_affected <> 1 THEN
        RAISE EXCEPTION '1: Owner update affected % rows', v_affected;
    END IF;

    INSERT INTO app.document_shares (
        document_tenant_id,
        document_id,
        shared_to_tenant_id,
        can_read,
        can_update
    )
    VALUES (
        app.get_current_tenant_id(),
        '20000000-0000-0000-0000-000000000099',
        '00000000-0000-0000-0000-000000000002',
        true,
        false
    );

    UPDATE app.document_shares
    SET can_read = false
    WHERE document_tenant_id = app.get_current_tenant_id()
      AND document_id = '20000000-0000-0000-0000-000000000099';
    GET DIAGNOSTICS v_affected = ROW_COUNT;
    IF v_affected <> 1 THEN
        RAISE EXCEPTION '1: Owner share update affected % rows', v_affected;
    END IF;

    DELETE FROM app.document_shares
    WHERE document_tenant_id = app.get_current_tenant_id()
      AND document_id = '20000000-0000-0000-0000-000000000099';

    DELETE FROM app.documents
    WHERE tenant_id = app.get_current_tenant_id()
      AND id = '20000000-0000-0000-0000-000000000099';
    GET DIAGNOSTICS v_affected = ROW_COUNT;
    IF v_affected <> 1 THEN
        RAISE EXCEPTION '1: Owner delete affected % rows', v_affected;
    END IF;

    -- 2: Tenants B and C see only explicitly shared Tenant A documents.
    PERFORM set_config(
        'app.tenant_id',
        '00000000-0000-0000-0000-000000000002',
        true
    );
    IF (SELECT count(*) FROM app.documents
        WHERE tenant_id = '00000000-0000-0000-0000-000000000001'
          AND id = '20000000-0000-0000-0000-000000000001') <> 1 THEN
        RAISE EXCEPTION '2: Tenant B cannot see shared document X';
    END IF;

    PERFORM set_config(
        'app.tenant_id',
        '00000000-0000-0000-0000-000000000003',
        true
    );
    IF (SELECT count(*) FROM app.documents
        WHERE tenant_id = '00000000-0000-0000-0000-000000000001'
          AND id = '20000000-0000-0000-0000-000000000001') <> 1 THEN
        RAISE EXCEPTION '2: Tenant C cannot see shared document X';
    END IF;

    -- 3: Tenant D has no effective share for document X.
    PERFORM set_config(
        'app.tenant_id',
        '00000000-0000-0000-0000-000000000004',
        true
    );
    IF (SELECT count(*) FROM app.documents
        WHERE tenant_id = '00000000-0000-0000-0000-000000000001') <> 0 THEN
        RAISE EXCEPTION '3: Tenant D can see a Tenant A document';
    END IF;

    -- 4: A share for one document does not expose another document.
    PERFORM set_config(
        'app.tenant_id',
        '00000000-0000-0000-0000-000000000002',
        true
    );
    IF (SELECT count(*) FROM app.documents
        WHERE tenant_id = '00000000-0000-0000-0000-000000000001'
          AND id = '20000000-0000-0000-0000-000000000002') <> 0 THEN
        RAISE EXCEPTION '4: Tenant B can see unshared document Y';
    END IF;

    -- 5: Removing a share immediately removes access for B and C.
    PERFORM set_config(
        'app.tenant_id',
        '00000000-0000-0000-0000-000000000001',
        true
    );
    DELETE FROM app.document_shares
    WHERE document_tenant_id = app.get_current_tenant_id()
      AND document_id = '20000000-0000-0000-0000-000000000001'
      AND shared_to_tenant_id IN (
          '00000000-0000-0000-0000-000000000002',
          '00000000-0000-0000-0000-000000000003'
      );

    PERFORM set_config(
        'app.tenant_id',
        '00000000-0000-0000-0000-000000000002',
        true
    );
    IF (SELECT count(*) FROM app.documents
        WHERE tenant_id = '00000000-0000-0000-0000-000000000001'
          AND id = '20000000-0000-0000-0000-000000000001') <> 0 THEN
        RAISE EXCEPTION '5: Tenant B retained access after share removal';
    END IF;

    PERFORM set_config(
        'app.tenant_id',
        '00000000-0000-0000-0000-000000000003',
        true
    );
    IF (SELECT count(*) FROM app.documents
        WHERE tenant_id = '00000000-0000-0000-0000-000000000001'
          AND id = '20000000-0000-0000-0000-000000000001') <> 0 THEN
        RAISE EXCEPTION '5: Tenant C retained access after share removal';
    END IF;

    PERFORM set_config(
        'app.tenant_id',
        '00000000-0000-0000-0000-000000000001',
        true
    );
    INSERT INTO app.document_shares (
        document_tenant_id,
        document_id,
        shared_to_tenant_id,
        can_read,
        can_update
    ) VALUES
    ('00000000-0000-0000-0000-000000000001',
     '20000000-0000-0000-0000-000000000001',
     '00000000-0000-0000-0000-000000000002',
     true,
     true),
    ('00000000-0000-0000-0000-000000000001',
     '20000000-0000-0000-0000-000000000001',
     '00000000-0000-0000-0000-000000000003',
     true,
     false);

    -- 6: A shared tenant cannot update the document or its tenant ID.
    PERFORM set_config(
        'app.tenant_id',
        '00000000-0000-0000-0000-000000000002',
        true
    );
    UPDATE app.documents
    SET tenant_id = '00000000-0000-0000-0000-000000000002'
    WHERE tenant_id = '00000000-0000-0000-0000-000000000001'
      AND id = '20000000-0000-0000-0000-000000000001';
    GET DIAGNOSTICS v_affected = ROW_COUNT;
    IF v_affected <> 0 THEN
        RAISE EXCEPTION '6: Shared tenant changed document ownership';
    END IF;

    -- 7: A shared tenant cannot create, change, or remove share settings.
    BEGIN
        INSERT INTO app.document_shares (
            document_tenant_id,
            document_id,
            shared_to_tenant_id,
            can_read,
            can_update
        )
        VALUES (
            '00000000-0000-0000-0000-000000000001',
            '20000000-0000-0000-0000-000000000002',
            '00000000-0000-0000-0000-000000000004',
            true,
            false
        );
        RAISE EXCEPTION '7: Shared tenant created a share setting';
    EXCEPTION WHEN insufficient_privilege THEN
        NULL;
    END;

    UPDATE app.document_shares
    SET can_update = false
    WHERE document_tenant_id = '00000000-0000-0000-0000-000000000001';
    GET DIAGNOSTICS v_affected = ROW_COUNT;
    IF v_affected <> 0 THEN
        RAISE EXCEPTION '7: Shared tenant changed a share setting';
    END IF;

    DELETE FROM app.document_shares
    WHERE document_tenant_id = '00000000-0000-0000-0000-000000000001';
    GET DIAGNOSTICS v_affected = ROW_COUNT;
    IF v_affected <> 0 THEN
        RAISE EXCEPTION '7: Shared tenant removed a share setting';
    END IF;

    -- 8: B and C inherit read access for document attachments.
    IF (SELECT count(*) FROM app.document_attachments
        WHERE tenant_id = '00000000-0000-0000-0000-000000000001'
          AND document_id = '20000000-0000-0000-0000-000000000001') <> 1 THEN
        RAISE EXCEPTION '8: Tenant B cannot see the shared attachment';
    END IF;

    PERFORM set_config(
        'app.tenant_id',
        '00000000-0000-0000-0000-000000000003',
        true
    );
    IF (SELECT count(*) FROM app.document_attachments
        WHERE tenant_id = '00000000-0000-0000-0000-000000000001'
          AND document_id = '20000000-0000-0000-0000-000000000001') <> 1 THEN
        RAISE EXCEPTION '8: Tenant C cannot see the shared attachment';
    END IF;

    -- 9: Comments remain private even when the parent document is shared.
    PERFORM set_config(
        'app.tenant_id',
        '00000000-0000-0000-0000-000000000002',
        true
    );
    IF (SELECT count(*) FROM app.document_comments
        WHERE tenant_id = '00000000-0000-0000-0000-000000000001'
          AND document_id = '20000000-0000-0000-0000-000000000001') <> 0 THEN
        RAISE EXCEPTION '9: Tenant B can see an owner-only comment';
    END IF;

    PERFORM set_config(
        'app.tenant_id',
        '00000000-0000-0000-0000-000000000003',
        true
    );
    IF (SELECT count(*) FROM app.document_comments
        WHERE tenant_id = '00000000-0000-0000-0000-000000000001'
          AND document_id = '20000000-0000-0000-0000-000000000001') <> 0 THEN
        RAISE EXCEPTION '9: Tenant C can see an owner-only comment';
    END IF;

    -- 10: Tenant B can update editable content through an update share.
    PERFORM set_config(
        'app.tenant_id',
        '00000000-0000-0000-0000-000000000002',
        true
    );
    UPDATE app.document_editable_content
    SET content = 'Updated by Tenant B'
    WHERE tenant_id = '00000000-0000-0000-0000-000000000001'
      AND document_id = '20000000-0000-0000-0000-000000000001';
    GET DIAGNOSTICS v_affected = ROW_COUNT;
    IF v_affected <> 1 THEN
        RAISE EXCEPTION '10: Tenant B update affected % rows', v_affected;
    END IF;

    -- 11: Update shares do not grant updates on documents or attachments.
    UPDATE app.documents
    SET title = 'Tenant B must not update this'
    WHERE tenant_id = '00000000-0000-0000-0000-000000000001'
      AND id = '20000000-0000-0000-0000-000000000001';
    GET DIAGNOSTICS v_affected = ROW_COUNT;
    IF v_affected <> 0 THEN
        RAISE EXCEPTION '11: Tenant B updated the shared document';
    END IF;

    UPDATE app.document_attachments
    SET filename = 'not-allowed.txt'
    WHERE tenant_id = '00000000-0000-0000-0000-000000000001'
      AND document_id = '20000000-0000-0000-0000-000000000001';
    GET DIAGNOSTICS v_affected = ROW_COUNT;
    IF v_affected <> 0 THEN
        RAISE EXCEPTION '11: Tenant B updated the shared attachment';
    END IF;

    -- 12: A read share does not let C update editable content.
    PERFORM set_config(
        'app.tenant_id',
        '00000000-0000-0000-0000-000000000003',
        true
    );
    UPDATE app.document_editable_content
    SET content = 'Not allowed from Tenant C'
    WHERE tenant_id = '00000000-0000-0000-0000-000000000001'
      AND document_id = '20000000-0000-0000-0000-000000000001';
    GET DIAGNOSTICS v_affected = ROW_COUNT;
    IF v_affected <> 0 THEN
        RAISE EXCEPTION '12: Read-only Tenant C updated editable content';
    END IF;

    -- 13: Child tables without an inherited share policy remain private.
    IF (SELECT count(*) FROM app.document_comments
        WHERE tenant_id = '00000000-0000-0000-0000-000000000001') <> 0 THEN
        RAISE EXCEPTION '13: A child table inherited a share implicitly';
    END IF;

    -- 14: Missing share data and missing tenant context both fail closed.
    PERFORM set_config(
        'app.tenant_id',
        '00000000-0000-0000-0000-000000000004',
        true
    );
    IF (SELECT count(*) FROM app.document_editable_content
        WHERE tenant_id = '00000000-0000-0000-0000-000000000001') <> 0 THEN
        RAISE EXCEPTION '14: Tenant D passed without an effective share';
    END IF;

    PERFORM set_config('app.tenant_id', '', true);
    IF (SELECT count(*) FROM app.documents) <> 0 THEN
        RAISE EXCEPTION '14: Missing tenant context exposed documents';
    END IF;

    -- 15: Adding an update share for B does not update C or D access.
    PERFORM set_config(
        'app.tenant_id',
        '00000000-0000-0000-0000-000000000003',
        true
    );
    UPDATE app.document_editable_content
    SET content = 'Tenant C is still read-only'
    WHERE tenant_id = '00000000-0000-0000-0000-000000000001';
    GET DIAGNOSTICS v_affected = ROW_COUNT;
    IF v_affected <> 0 THEN
        RAISE EXCEPTION '15: Tenant C inherited B update access';
    END IF;

    PERFORM set_config(
        'app.tenant_id',
        '00000000-0000-0000-0000-000000000004',
        true
    );
    UPDATE app.document_editable_content
    SET content = 'Tenant D is not shared'
    WHERE tenant_id = '00000000-0000-0000-0000-000000000001';
    GET DIAGNOSTICS v_affected = ROW_COUNT;
    IF v_affected <> 0 THEN
        RAISE EXCEPTION '15: Tenant D inherited B update access';
    END IF;
END;
$$;

ROLLBACK;
