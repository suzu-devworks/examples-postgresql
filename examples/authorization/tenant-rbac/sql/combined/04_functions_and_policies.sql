-- Run as app_owner or a database administrator.
CREATE FUNCTION app.current_tenant_id()
RETURNS uuid
LANGUAGE sql
STABLE
AS $$
    SELECT NULLIF(current_setting('app.tenant_id', true), '')::uuid;
$$;

CREATE FUNCTION app.current_user_id()
RETURNS uuid
LANGUAGE sql
STABLE
AS $$
    SELECT NULLIF(current_setting('app.user_id', true), '')::uuid;
$$;

ALTER FUNCTION app.current_tenant_id() OWNER TO app_owner;
ALTER FUNCTION app.current_user_id() OWNER TO app_owner;

REVOKE ALL ON FUNCTION app.current_tenant_id() FROM PUBLIC;
REVOKE ALL ON FUNCTION app.current_user_id() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION app.current_tenant_id() TO app_runtime;
GRANT EXECUTE ON FUNCTION app.current_user_id() TO app_runtime;

CREATE FUNCTION app.has_permission(p_permission_name text)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = pg_catalog, app
AS $$
    SELECT EXISTS
    (
        SELECT 1
        FROM app.user_roles AS ur
        JOIN app.role_permissions AS rp
            ON rp.role_id = ur.role_id
        JOIN app.permissions AS p
            ON p.id = rp.permission_id
        WHERE ur.tenant_id = app.current_tenant_id()
          AND ur.user_id = app.current_user_id()
          AND p.name = p_permission_name
    );
$$;

ALTER FUNCTION app.has_permission(text) OWNER TO app_owner;
REVOKE ALL ON FUNCTION app.has_permission(text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION app.has_permission(text) TO app_runtime;

ALTER TABLE app.users ENABLE ROW LEVEL SECURITY;
ALTER TABLE app.users FORCE ROW LEVEL SECURITY;

ALTER TABLE app.documents ENABLE ROW LEVEL SECURITY;
ALTER TABLE app.documents FORCE ROW LEVEL SECURITY;

-- user_roles has RLS enabled, but not FORCE RLS.
-- The SECURITY DEFINER function owned by app_owner (the table owner)
-- must be able to read all user_roles rows for permission evaluation.
-- app_runtime is not the owner and has no BYPASSRLS attribute.
ALTER TABLE app.user_roles ENABLE ROW LEVEL SECURITY;
ALTER TABLE app.user_roles NO FORCE ROW LEVEL SECURITY;

-- Tenant boundary: RESTRICTIVE means it is ANDed with permissive policies.
CREATE POLICY users_tenant_isolation
ON app.users
AS RESTRICTIVE
FOR ALL TO app_runtime
USING (tenant_id = app.current_tenant_id())
WITH CHECK (tenant_id = app.current_tenant_id());

CREATE POLICY user_roles_tenant_isolation
ON app.user_roles
AS RESTRICTIVE
FOR ALL TO app_runtime
USING (tenant_id = app.current_tenant_id())
WITH CHECK (tenant_id = app.current_tenant_id());

CREATE POLICY documents_tenant_isolation
ON app.documents
AS RESTRICTIVE
FOR ALL TO app_runtime
USING (tenant_id = app.current_tenant_id())
WITH CHECK (tenant_id = app.current_tenant_id());

-- users: runtime can read tenant users only with user.read.
CREATE POLICY users_select
ON app.users
AS PERMISSIVE
FOR SELECT TO app_runtime
USING (app.has_permission('user.read'));

-- user_roles: users can read their own assignments; user.role.read
-- permits reading all assignments in the current tenant.
CREATE POLICY user_roles_select
ON app.user_roles
AS PERMISSIVE
FOR SELECT TO app_runtime
USING
(
    user_id = app.current_user_id()
    OR app.has_permission('user.role.read')
);

CREATE POLICY user_roles_insert
ON app.user_roles
AS PERMISSIVE
FOR INSERT TO app_runtime
WITH CHECK
(
    app.has_permission('user.role.assign')
    AND user_id <> app.current_user_id()
);

CREATE POLICY user_roles_delete
ON app.user_roles
AS PERMISSIVE
FOR DELETE TO app_runtime
USING
(
    app.has_permission('user.role.assign')
    AND user_id <> app.current_user_id()
);

-- documents: RBAC permissions are permissive; tenant policy remains mandatory.
CREATE POLICY documents_select
ON app.documents
AS PERMISSIVE
FOR SELECT TO app_runtime
USING (app.has_permission('document.read'));

CREATE POLICY documents_insert
ON app.documents
AS PERMISSIVE
FOR INSERT TO app_runtime
WITH CHECK (app.has_permission('document.create'));

CREATE POLICY documents_update
ON app.documents
AS PERMISSIVE
FOR UPDATE TO app_runtime
USING (app.has_permission('document.update'))
WITH CHECK (app.has_permission('document.update'));

CREATE POLICY documents_delete
ON app.documents
AS PERMISSIVE
FOR DELETE TO app_runtime
USING (app.has_permission('document.delete'));
