SET ROLE app_owner;

CREATE FUNCTION app.current_user_id()
RETURNS uuid
LANGUAGE sql
STABLE
AS $function$
    SELECT NULLIF(current_setting('app.user_id', true), '')::uuid;
$function$;

REVOKE ALL ON FUNCTION app.current_user_id() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION app.current_user_id() TO app_runtime;

-- SECURITY DEFINER is used so this check can inspect user_roles without
-- recursively invoking user_roles' own RLS policy. The function owner is
-- app_owner, which owns user_roles; user_roles intentionally has no FORCE RLS.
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
        JOIN app.role_permissions AS rp ON rp.role_id = ur.role_id
        JOIN app.permissions AS p ON p.id = rp.permission_id
        WHERE ur.tenant_id = app.current_tenant_id()
          AND ur.user_id = app.current_user_id()
          AND p.name = p_permission_name
    );
$function$;

REVOKE ALL ON FUNCTION app.has_permission(text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION app.has_permission(text) TO app_runtime;

ALTER TABLE app.user_roles ENABLE ROW LEVEL SECURITY;
-- No FORCE RLS here: app_owner must be able to inspect assignments inside
-- the SECURITY DEFINER permission function. app_runtime is not the owner.

CREATE POLICY user_roles_tenant_isolation
ON app.user_roles AS RESTRICTIVE FOR ALL TO app_runtime
USING (tenant_id = app.current_tenant_id())
WITH CHECK (tenant_id = app.current_tenant_id());

-- Replace Part 1's broad within-tenant policies with RBAC policies.
DROP POLICY users_tenant_access ON app.users;
DROP POLICY documents_tenant_access ON app.documents;

CREATE POLICY documents_select
ON app.documents AS PERMISSIVE FOR SELECT TO app_runtime
USING (app.has_permission('document.read'));

CREATE POLICY documents_insert
ON app.documents AS PERMISSIVE FOR INSERT TO app_runtime
WITH CHECK (app.has_permission('document.create'));

CREATE POLICY documents_update
ON app.documents AS PERMISSIVE FOR UPDATE TO app_runtime
USING (app.has_permission('document.update'))
WITH CHECK (app.has_permission('document.update'));

CREATE POLICY documents_delete
ON app.documents AS PERMISSIVE FOR DELETE TO app_runtime
USING (app.has_permission('document.delete'));

CREATE POLICY users_select
ON app.users AS PERMISSIVE FOR SELECT TO app_runtime
USING (app.has_permission('user.read'));

CREATE POLICY user_roles_select
ON app.user_roles AS PERMISSIVE FOR SELECT TO app_runtime
USING
(
    (tenant_id = app.current_tenant_id() AND user_id = app.current_user_id())
    OR app.has_permission('user.role.read')
);

CREATE POLICY user_roles_insert
ON app.user_roles AS PERMISSIVE FOR INSERT TO app_runtime
WITH CHECK
(
    app.has_permission('user.role.assign')
    AND user_id <> app.current_user_id()
);

CREATE POLICY user_roles_delete
ON app.user_roles AS PERMISSIVE FOR DELETE TO app_runtime
USING
(
    app.has_permission('user.role.assign')
    AND user_id <> app.current_user_id()
);

RESET ROLE;
