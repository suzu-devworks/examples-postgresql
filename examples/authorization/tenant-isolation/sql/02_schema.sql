-- Run as a database administrator in demo_authz_isolation.
CREATE SCHEMA app AUTHORIZATION app_owner;
REVOKE ALL ON SCHEMA app FROM PUBLIC;
GRANT USAGE ON SCHEMA app TO app_runtime;

SET ROLE app_owner;

CREATE TABLE app.tenants (
    id uuid PRIMARY KEY,
    name text NOT NULL
);

CREATE TABLE app.users (
    tenant_id uuid NOT NULL REFERENCES app.tenants (id),
    id uuid NOT NULL,
    username text NOT NULL,
    PRIMARY KEY (tenant_id, id),
    UNIQUE (tenant_id, username)
);

CREATE TABLE app.documents (
    tenant_id uuid NOT NULL REFERENCES app.tenants (id),
    id uuid NOT NULL,
    created_by uuid NOT NULL,
    title text NOT NULL,
    PRIMARY KEY (tenant_id, id),
    FOREIGN KEY (tenant_id, created_by)
        REFERENCES app.users (tenant_id, id)
);

CREATE FUNCTION app.current_tenant_id()
RETURNS uuid
LANGUAGE sql
STABLE
AS $$
    SELECT NULLIF(current_setting('app.tenant_id', true), '')::uuid;
$$;

REVOKE ALL ON FUNCTION app.current_tenant_id() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION app.current_tenant_id() TO app_runtime;

ALTER TABLE app.users ENABLE ROW LEVEL SECURITY;
ALTER TABLE app.users FORCE ROW LEVEL SECURITY;
ALTER TABLE app.documents ENABLE ROW LEVEL SECURITY;
ALTER TABLE app.documents FORCE ROW LEVEL SECURITY;

CREATE POLICY users_tenant_isolation ON app.users
AS RESTRICTIVE FOR ALL TO app_runtime
USING (tenant_id = app.current_tenant_id())
WITH CHECK (tenant_id = app.current_tenant_id());

CREATE POLICY documents_tenant_isolation ON app.documents
AS RESTRICTIVE FOR ALL TO app_runtime
USING (tenant_id = app.current_tenant_id())
WITH CHECK (tenant_id = app.current_tenant_id());

CREATE POLICY users_tenant_access ON app.users
FOR SELECT TO app_runtime
USING (true);

CREATE POLICY documents_tenant_access ON app.documents
FOR ALL TO app_runtime
USING (true) WITH CHECK (true);

GRANT SELECT ON app.users TO app_runtime;
GRANT SELECT, INSERT, UPDATE, DELETE ON app.documents TO app_runtime;

RESET ROLE;
