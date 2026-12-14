-- Run as a database administrator in demo_authz_isolation.
CREATE SCHEMA app AUTHORIZATION app_owner;
REVOKE ALL ON SCHEMA app FROM PUBLIC;
GRANT USAGE ON SCHEMA app TO app_runtime;

SET ROLE app_owner;

CREATE TABLE app.tenants(
  id UUID PRIMARY KEY,
  name TEXT NOT NULL
);

CREATE TABLE app.users(
  tenant_id UUID NOT NULL REFERENCES app.tenants(id),
  id UUID NOT NULL,
  username TEXT NOT NULL,
  PRIMARY KEY (tenant_id, id),
  UNIQUE (tenant_id, username)
);

CREATE TABLE app.documents(
  tenant_id UUID NOT NULL REFERENCES app.tenants(id),
  id UUID NOT NULL,
  created_by UUID NOT NULL,
  title TEXT NOT NULL,
  PRIMARY KEY (tenant_id, id),
  FOREIGN KEY (tenant_id, created_by) REFERENCES app.users(tenant_id, id)
);

CREATE FUNCTION app.get_current_tenant_id()
  RETURNS UUID
  LANGUAGE sql
  STABLE
  AS $$
  SELECT
    NULLIF(CURRENT_SETTING('app.tenant_id', TRUE), '')::UUID;
$$;

REVOKE ALL ON FUNCTION app.get_current_tenant_id() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION app.get_current_tenant_id() TO app_runtime;

ALTER TABLE app.users ENABLE ROW LEVEL SECURITY;
ALTER TABLE app.documents ENABLE ROW LEVEL SECURITY;

CREATE POLICY users_tenant_isolation ON app.users AS RESTRICTIVE
  FOR ALL TO app_runtime
  USING (tenant_id = app.get_current_tenant_id())
  WITH CHECK (tenant_id = app.get_current_tenant_id());

CREATE POLICY documents_tenant_isolation ON app.documents AS RESTRICTIVE
  FOR ALL TO app_runtime
  USING (tenant_id = app.get_current_tenant_id())
  WITH CHECK (tenant_id = app.get_current_tenant_id());

CREATE POLICY users_tenant_access ON app.users
  FOR SELECT TO app_runtime
  USING (TRUE);

CREATE POLICY documents_tenant_access ON app.documents
  FOR ALL TO app_runtime
  USING (TRUE)
  WITH CHECK (TRUE);

GRANT SELECT ON app.users TO app_runtime;
GRANT SELECT, INSERT, UPDATE, DELETE ON app.documents TO app_runtime;

RESET ROLE;
