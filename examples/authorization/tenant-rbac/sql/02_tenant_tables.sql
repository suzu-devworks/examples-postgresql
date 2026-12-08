SET ROLE app_owner;

CREATE TABLE app.tenants
(
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    name text NOT NULL,
    created_at timestamptz NOT NULL DEFAULT current_timestamp
);

CREATE TABLE app.users
(
    tenant_id uuid NOT NULL,
    id uuid NOT NULL DEFAULT gen_random_uuid(),
    username text NOT NULL,
    created_at timestamptz NOT NULL DEFAULT current_timestamp,
    CONSTRAINT pk_users PRIMARY KEY (tenant_id, id),
    CONSTRAINT fk_users_tenant FOREIGN KEY (tenant_id) REFERENCES app.tenants (id),
    CONSTRAINT uq_users_tenant_username UNIQUE (tenant_id, username)
);

CREATE TABLE app.documents
(
    tenant_id uuid NOT NULL,
    id uuid NOT NULL DEFAULT gen_random_uuid(),
    created_by uuid NOT NULL,
    title text NOT NULL,
    content text,
    created_at timestamptz NOT NULL DEFAULT current_timestamp,
    updated_at timestamptz NOT NULL DEFAULT current_timestamp,
    CONSTRAINT pk_documents PRIMARY KEY (tenant_id, id),
    CONSTRAINT fk_documents_tenant FOREIGN KEY (tenant_id) REFERENCES app.tenants (id),
    CONSTRAINT fk_documents_created_by
        FOREIGN KEY (tenant_id, created_by) REFERENCES app.users (tenant_id, id)
);

CREATE INDEX ix_documents_tenant_created_by
    ON app.documents (tenant_id, created_by);

RESET ROLE;
