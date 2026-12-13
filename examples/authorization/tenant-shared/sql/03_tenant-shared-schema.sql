-- Run as a database administrator after 02_tenant-isolation-schema.sql.
\set ON_ERROR_STOP on

SET ROLE app_owner;

CREATE TABLE app.document_shares (
    document_tenant_id uuid NOT NULL,
    document_id uuid NOT NULL,
    shared_to_tenant_id uuid NOT NULL REFERENCES app.tenants (id),
    can_read boolean NOT NULL DEFAULT false,
    can_update boolean NOT NULL DEFAULT false,
    PRIMARY KEY (
        document_tenant_id,
        document_id,
        shared_to_tenant_id
    ),
    FOREIGN KEY (document_tenant_id, document_id)
        REFERENCES app.documents (tenant_id, id)
        ON DELETE CASCADE,
    CHECK (document_tenant_id <> shared_to_tenant_id),
    CHECK (NOT can_update OR can_read)
);

CREATE TABLE app.document_attachments (
    tenant_id uuid NOT NULL,
    id uuid NOT NULL,
    document_id uuid NOT NULL,
    filename text NOT NULL,
    PRIMARY KEY (tenant_id, id),
    FOREIGN KEY (tenant_id, document_id)
        REFERENCES app.documents (tenant_id, id)
        ON DELETE CASCADE
);

CREATE TABLE app.document_comments (
    tenant_id uuid NOT NULL,
    id uuid NOT NULL,
    document_id uuid NOT NULL,
    body text NOT NULL,
    PRIMARY KEY (tenant_id, id),
    FOREIGN KEY (tenant_id, document_id)
        REFERENCES app.documents (tenant_id, id)
        ON DELETE CASCADE
);

CREATE TABLE app.document_editable_content (
    tenant_id uuid NOT NULL,
    document_id uuid NOT NULL,
    content text NOT NULL,
    PRIMARY KEY (tenant_id, document_id),
    FOREIGN KEY (tenant_id, document_id)
        REFERENCES app.documents (tenant_id, id)
        ON DELETE CASCADE
);

CREATE FUNCTION app.can_read_shared_document(
    p_document_tenant_id uuid,
    p_document_id uuid
)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = pg_catalog, app
AS $$
    SELECT EXISTS (
        SELECT 1
        FROM app.document_shares AS shares
        WHERE shares.document_tenant_id = p_document_tenant_id
          AND shares.document_id = p_document_id
          AND shares.shared_to_tenant_id = app.get_current_tenant_id()
          AND shares.can_read
    );
$$;

CREATE FUNCTION app.can_update_shared_document(
    p_document_tenant_id uuid,
    p_document_id uuid
)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = pg_catalog, app
AS $$
    SELECT EXISTS (
        SELECT 1
        FROM app.document_shares AS shares
        WHERE shares.document_tenant_id = p_document_tenant_id
          AND shares.document_id = p_document_id
          AND shares.shared_to_tenant_id = app.get_current_tenant_id()
          AND shares.can_read
          AND shares.can_update
    );
$$;

REVOKE ALL ON FUNCTION app.can_read_shared_document(uuid, uuid) FROM PUBLIC;
REVOKE ALL ON FUNCTION app.can_update_shared_document(uuid, uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION app.can_read_shared_document(uuid, uuid)
    TO app_runtime;
GRANT EXECUTE ON FUNCTION app.can_update_shared_document(uuid, uuid)
    TO app_runtime;

ALTER TABLE app.document_shares ENABLE ROW LEVEL SECURITY;
ALTER TABLE app.document_attachments ENABLE ROW LEVEL SECURITY;
ALTER TABLE app.document_comments ENABLE ROW LEVEL SECURITY;
ALTER TABLE app.document_editable_content ENABLE ROW LEVEL SECURITY;

-- The prerequisite schema grants access only inside the current tenant.
-- Shared reads replace that strict document boundary without changing users.
DROP POLICY documents_tenant_isolation ON app.documents;
DROP POLICY documents_tenant_access ON app.documents;

CREATE POLICY documents_select_boundary ON app.documents
AS RESTRICTIVE FOR SELECT TO app_runtime
USING (
    tenant_id = app.get_current_tenant_id()
    OR app.can_read_shared_document(tenant_id, id)
);

CREATE POLICY documents_insert_boundary ON app.documents
AS RESTRICTIVE FOR INSERT TO app_runtime
WITH CHECK (tenant_id = app.get_current_tenant_id());

CREATE POLICY documents_update_boundary ON app.documents
AS RESTRICTIVE FOR UPDATE TO app_runtime
USING (tenant_id = app.get_current_tenant_id())
WITH CHECK (tenant_id = app.get_current_tenant_id());

CREATE POLICY documents_delete_boundary ON app.documents
AS RESTRICTIVE FOR DELETE TO app_runtime
USING (tenant_id = app.get_current_tenant_id());

CREATE POLICY documents_access ON app.documents
FOR ALL TO app_runtime
USING (true)
WITH CHECK (true);

CREATE POLICY document_shares_boundary ON app.document_shares
AS RESTRICTIVE FOR ALL TO app_runtime
USING (document_tenant_id = app.get_current_tenant_id())
WITH CHECK (document_tenant_id = app.get_current_tenant_id());

CREATE POLICY document_shares_access ON app.document_shares
FOR ALL TO app_runtime
USING (true)
WITH CHECK (true);

CREATE POLICY document_attachments_select_boundary
ON app.document_attachments
AS RESTRICTIVE FOR SELECT TO app_runtime
USING (
    tenant_id = app.get_current_tenant_id()
    OR app.can_read_shared_document(tenant_id, document_id)
);

CREATE POLICY document_attachments_insert_boundary
ON app.document_attachments
AS RESTRICTIVE FOR INSERT TO app_runtime
WITH CHECK (tenant_id = app.get_current_tenant_id());

CREATE POLICY document_attachments_update_boundary
ON app.document_attachments
AS RESTRICTIVE FOR UPDATE TO app_runtime
USING (tenant_id = app.get_current_tenant_id())
WITH CHECK (tenant_id = app.get_current_tenant_id());

CREATE POLICY document_attachments_delete_boundary
ON app.document_attachments
AS RESTRICTIVE FOR DELETE TO app_runtime
USING (tenant_id = app.get_current_tenant_id());

CREATE POLICY document_attachments_access ON app.document_attachments
FOR ALL TO app_runtime
USING (true)
WITH CHECK (true);

CREATE POLICY document_comments_owner_boundary ON app.document_comments
AS RESTRICTIVE FOR ALL TO app_runtime
USING (tenant_id = app.get_current_tenant_id())
WITH CHECK (tenant_id = app.get_current_tenant_id());

CREATE POLICY document_comments_access ON app.document_comments
FOR ALL TO app_runtime
USING (true)
WITH CHECK (true);

CREATE POLICY document_editable_content_select_boundary
ON app.document_editable_content
AS RESTRICTIVE FOR SELECT TO app_runtime
USING (
    tenant_id = app.get_current_tenant_id()
    OR app.can_read_shared_document(tenant_id, document_id)
);

CREATE POLICY document_editable_content_insert_boundary
ON app.document_editable_content
AS RESTRICTIVE FOR INSERT TO app_runtime
WITH CHECK (tenant_id = app.get_current_tenant_id());

CREATE POLICY document_editable_content_update_boundary
ON app.document_editable_content
AS RESTRICTIVE FOR UPDATE TO app_runtime
USING (
    tenant_id = app.get_current_tenant_id()
    OR app.can_update_shared_document(tenant_id, document_id)
)
WITH CHECK (
    tenant_id = app.get_current_tenant_id()
    OR app.can_update_shared_document(tenant_id, document_id)
);

CREATE POLICY document_editable_content_delete_boundary
ON app.document_editable_content
AS RESTRICTIVE FOR DELETE TO app_runtime
USING (tenant_id = app.get_current_tenant_id());

CREATE POLICY document_editable_content_access
ON app.document_editable_content
FOR ALL TO app_runtime
USING (true)
WITH CHECK (true);

GRANT SELECT, INSERT, UPDATE, DELETE ON app.document_shares TO app_runtime;
GRANT SELECT, INSERT, UPDATE, DELETE
    ON app.document_attachments, app.document_comments
    TO app_runtime;
GRANT SELECT, INSERT, DELETE
    ON app.document_editable_content
    TO app_runtime;
GRANT UPDATE (content)
    ON app.document_editable_content
    TO app_runtime;

RESET ROLE;
