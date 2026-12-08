SET ROLE app_owner;

CREATE FUNCTION app.current_tenant_id()
RETURNS uuid
LANGUAGE sql
STABLE
AS $function$
    SELECT NULLIF(current_setting('app.tenant_id', true), '')::uuid;
$function$;

REVOKE ALL ON FUNCTION app.current_tenant_id() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION app.current_tenant_id() TO app_runtime;

ALTER TABLE app.users ENABLE ROW LEVEL SECURITY;
ALTER TABLE app.users FORCE ROW LEVEL SECURITY;
ALTER TABLE app.documents ENABLE ROW LEVEL SECURITY;
ALTER TABLE app.documents FORCE ROW LEVEL SECURITY;

-- RESTRICTIVE tenant policies are ANDed with applicable permissive policies.
CREATE POLICY users_tenant_isolation
ON app.users AS RESTRICTIVE FOR ALL TO app_runtime
USING (tenant_id = app.current_tenant_id())
WITH CHECK (tenant_id = app.current_tenant_id());

CREATE POLICY documents_tenant_isolation
ON app.documents AS RESTRICTIVE FOR ALL TO app_runtime
USING (tenant_id = app.current_tenant_id())
WITH CHECK (tenant_id = app.current_tenant_id());

-- Part 1 intentionally allows all operations inside the current tenant.
-- Part 2 removes these broad policies and replaces them with RBAC policies.
CREATE POLICY users_tenant_access
ON app.users AS PERMISSIVE FOR ALL TO app_runtime
USING (true)
WITH CHECK (true);

CREATE POLICY documents_tenant_access
ON app.documents AS PERMISSIVE FOR ALL TO app_runtime
USING (true)
WITH CHECK (true);

RESET ROLE;
