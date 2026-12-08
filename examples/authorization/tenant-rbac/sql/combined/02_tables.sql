-- Run as app_owner or a database administrator.
CREATE TABLE app.tenants
(
    id         uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    name       text NOT NULL,
    created_at timestamptz NOT NULL DEFAULT current_timestamp
);

CREATE TABLE app.users
(
    tenant_id  uuid NOT NULL,
    id         uuid NOT NULL DEFAULT gen_random_uuid(),
    username   text NOT NULL,
    created_at timestamptz NOT NULL DEFAULT current_timestamp,
    CONSTRAINT pk_users PRIMARY KEY (tenant_id, id),
    CONSTRAINT fk_users_tenant FOREIGN KEY (tenant_id)
        REFERENCES app.tenants (id),
    CONSTRAINT uq_users_tenant_username UNIQUE (tenant_id, username)
);

CREATE TABLE app.roles
(
    id          uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    name        text NOT NULL,
    description text,
    CONSTRAINT uq_roles_name UNIQUE (name)
);

CREATE TABLE app.permissions
(
    id          uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    name        text NOT NULL,
    description text,
    CONSTRAINT uq_permissions_name UNIQUE (name)
);

CREATE TABLE app.role_permissions
(
    role_id       uuid NOT NULL,
    permission_id uuid NOT NULL,
    CONSTRAINT pk_role_permissions PRIMARY KEY (role_id, permission_id),
    CONSTRAINT fk_role_permissions_role FOREIGN KEY (role_id)
        REFERENCES app.roles (id),
    CONSTRAINT fk_role_permissions_permission FOREIGN KEY (permission_id)
        REFERENCES app.permissions (id)
);

CREATE TABLE app.user_roles
(
    tenant_id uuid NOT NULL,
    user_id   uuid NOT NULL,
    role_id   uuid NOT NULL,
    CONSTRAINT pk_user_roles PRIMARY KEY (tenant_id, user_id, role_id),
    CONSTRAINT fk_user_roles_user FOREIGN KEY (tenant_id, user_id)
        REFERENCES app.users (tenant_id, id),
    CONSTRAINT fk_user_roles_role FOREIGN KEY (role_id)
        REFERENCES app.roles (id)
);

CREATE TABLE app.documents
(
    tenant_id  uuid NOT NULL,
    id         uuid NOT NULL DEFAULT gen_random_uuid(),
    created_by uuid NOT NULL,
    title      text NOT NULL,
    content    text,
    created_at timestamptz NOT NULL DEFAULT current_timestamp,
    updated_at timestamptz NOT NULL DEFAULT current_timestamp,
    CONSTRAINT pk_documents PRIMARY KEY (tenant_id, id),
    CONSTRAINT fk_documents_tenant FOREIGN KEY (tenant_id)
        REFERENCES app.tenants (id),
    CONSTRAINT fk_documents_created_by FOREIGN KEY (tenant_id, created_by)
        REFERENCES app.users (tenant_id, id)
);

-- Reverse lookup indexes; retain only if workload measurements justify them.
CREATE INDEX ix_user_roles_role_id_user_id
    ON app.user_roles (role_id, user_id);

CREATE INDEX ix_role_permissions_permission_id_role_id
    ON app.role_permissions (permission_id, role_id);

CREATE INDEX ix_documents_tenant_created_by
    ON app.documents (tenant_id, created_by);

ALTER TABLE app.tenants OWNER TO app_owner;
ALTER TABLE app.users OWNER TO app_owner;
ALTER TABLE app.roles OWNER TO app_owner;
ALTER TABLE app.permissions OWNER TO app_owner;
ALTER TABLE app.role_permissions OWNER TO app_owner;
ALTER TABLE app.user_roles OWNER TO app_owner;
ALTER TABLE app.documents OWNER TO app_owner;
