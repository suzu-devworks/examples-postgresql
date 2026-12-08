SET ROLE app_owner;

CREATE TABLE app.roles
(
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    name text NOT NULL,
    description text,
    CONSTRAINT uq_roles_name UNIQUE (name)
);

CREATE TABLE app.permissions
(
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    name text NOT NULL,
    description text,
    CONSTRAINT uq_permissions_name UNIQUE (name)
);

CREATE TABLE app.role_permissions
(
    role_id uuid NOT NULL,
    permission_id uuid NOT NULL,
    CONSTRAINT pk_role_permissions PRIMARY KEY (role_id, permission_id),
    CONSTRAINT fk_role_permissions_role FOREIGN KEY (role_id) REFERENCES app.roles (id),
    CONSTRAINT fk_role_permissions_permission FOREIGN KEY (permission_id) REFERENCES app.permissions (id)
);

CREATE TABLE app.user_roles
(
    tenant_id uuid NOT NULL,
    user_id uuid NOT NULL,
    role_id uuid NOT NULL,
    CONSTRAINT pk_user_roles PRIMARY KEY (tenant_id, user_id, role_id),
    CONSTRAINT fk_user_roles_user
        FOREIGN KEY (tenant_id, user_id) REFERENCES app.users (tenant_id, id),
    CONSTRAINT fk_user_roles_role FOREIGN KEY (role_id) REFERENCES app.roles (id)
);

CREATE INDEX ix_user_roles_role_id ON app.user_roles (role_id, user_id);
CREATE INDEX ix_role_permissions_permission_id
    ON app.role_permissions (permission_id, role_id);

RESET ROLE;
