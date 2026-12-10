-- Run as a database administrator after 02_tenant-isolation-schema.sql.
\set ON_ERROR_STOP on

SET ROLE app_owner;

CREATE TABLE app.roles
(
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    name text NOT NULL,
    CONSTRAINT uq_roles_name UNIQUE (name)
);

CREATE TABLE app.permissions
(
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    name text NOT NULL,
    CONSTRAINT uq_permissions_name UNIQUE (name)
);

CREATE TABLE app.role_permissions
(
    role_id uuid NOT NULL,
    permission_id uuid NOT NULL,
    CONSTRAINT pk_role_permissions PRIMARY KEY (role_id, permission_id),
    CONSTRAINT fk_role_permissions_role
        FOREIGN KEY (role_id) REFERENCES app.roles (id),
    CONSTRAINT fk_role_permissions_permission
        FOREIGN KEY (permission_id) REFERENCES app.permissions (id)
);

CREATE TABLE app.user_roles
(
    tenant_id uuid NOT NULL,
    user_id uuid NOT NULL,
    role_id uuid NOT NULL,
    CONSTRAINT pk_user_roles PRIMARY KEY (tenant_id, user_id, role_id),
    CONSTRAINT fk_user_roles_user
        FOREIGN KEY (tenant_id, user_id) REFERENCES app.users (tenant_id, id),
    CONSTRAINT fk_user_roles_role
        FOREIGN KEY (role_id) REFERENCES app.roles (id)
);

CREATE FUNCTION app.get_current_user_id()
RETURNS uuid
LANGUAGE sql
STABLE
AS $function$
    SELECT NULLIF(current_setting('app.user_id', true), '')::uuid;
$function$;

REVOKE ALL ON FUNCTION app.get_current_user_id() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION app.get_current_user_id() TO app_runtime;

-- The function owner must be able to read user_roles without re-entering
-- user_roles_select. app_owner owns the table, and FORCE RLS is not enabled.
CREATE FUNCTION app.has_permission(p_permission_name text)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = pg_catalog, app
AS $function$
    SELECT EXISTS
    (
        SELECT 1
        FROM app.user_roles AS ur
        INNER JOIN app.role_permissions AS rp ON rp.role_id = ur.role_id
        INNER JOIN app.permissions AS p ON p.id = rp.permission_id
        WHERE ur.tenant_id = app.get_current_tenant_id()
          AND ur.user_id = app.get_current_user_id()
          AND p.name = p_permission_name
    );
$function$;

REVOKE ALL ON FUNCTION app.has_permission(text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION app.has_permission(text) TO app_runtime;

REVOKE ALL ON app.roles, app.permissions, app.role_permissions, app.user_roles
    FROM PUBLIC;
REVOKE ALL ON app.roles, app.permissions, app.role_permissions, app.user_roles
    FROM app_runtime;

GRANT SELECT ON app.roles, app.permissions, app.role_permissions TO app_runtime;
GRANT SELECT, INSERT, DELETE ON app.user_roles TO app_runtime;

ALTER TABLE app.user_roles ENABLE ROW LEVEL SECURITY;

CREATE POLICY user_roles_tenant_isolation
ON app.user_roles
AS RESTRICTIVE
FOR ALL
TO app_runtime
USING (tenant_id = app.get_current_tenant_id())
WITH CHECK (tenant_id = app.get_current_tenant_id());

-- The prerequisite policies grant broad access within the tenant. RBAC and
-- owner access replace them with specific permissive policies.
DROP POLICY users_tenant_access ON app.users;
DROP POLICY documents_tenant_access ON app.documents;

CREATE POLICY users_select
ON app.users
AS PERMISSIVE
FOR SELECT
TO app_runtime
USING (app.has_permission('user.read'));

CREATE POLICY documents_select
ON app.documents
AS PERMISSIVE
FOR SELECT
TO app_runtime
USING (app.has_permission('document.read'));

CREATE POLICY documents_insert
ON app.documents
AS PERMISSIVE
FOR INSERT
TO app_runtime
WITH CHECK (app.has_permission('document.create'));

CREATE POLICY documents_update
ON app.documents
AS PERMISSIVE
FOR UPDATE
TO app_runtime
USING (app.has_permission('document.update'))
WITH CHECK (app.has_permission('document.update'));

CREATE POLICY documents_delete
ON app.documents
AS PERMISSIVE
FOR DELETE
TO app_runtime
USING (app.has_permission('document.delete'));

CREATE POLICY documents_owner_access
ON app.documents
AS PERMISSIVE
FOR ALL
TO app_runtime
USING (created_by = app.get_current_user_id())
WITH CHECK (created_by = app.get_current_user_id());

CREATE POLICY user_roles_select
ON app.user_roles
AS PERMISSIVE
FOR SELECT
TO app_runtime
USING
(
    user_id = app.get_current_user_id()
    OR app.has_permission('user.role.read')
);

CREATE POLICY user_roles_insert
ON app.user_roles
AS PERMISSIVE
FOR INSERT
TO app_runtime
WITH CHECK
(
    app.has_permission('user.role.assign')
    AND user_id <> app.get_current_user_id()
);

CREATE POLICY user_roles_delete
ON app.user_roles
AS PERMISSIVE
FOR DELETE
TO app_runtime
USING
(
    app.has_permission('user.role.assign')
    AND user_id <> app.get_current_user_id()
);

RESET ROLE;
