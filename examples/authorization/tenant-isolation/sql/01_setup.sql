-- Run as a superuser in a dedicated, empty PostgreSQL cluster.
CREATE ROLE tenant_isolation_owner NOLOGIN NOSUPERUSER NOBYPASSRLS;
CREATE ROLE tenant_isolation_runtime NOLOGIN NOSUPERUSER NOBYPASSRLS;

CREATE SCHEMA tenant_isolation AUTHORIZATION tenant_isolation_owner;
REVOKE ALL ON SCHEMA tenant_isolation FROM PUBLIC;
GRANT USAGE ON SCHEMA tenant_isolation TO tenant_isolation_runtime;

SET ROLE tenant_isolation_owner;

CREATE TABLE tenant_isolation.tenants (
    id uuid PRIMARY KEY,
    name text NOT NULL
);

CREATE TABLE tenant_isolation.users (
    tenant_id uuid NOT NULL REFERENCES tenant_isolation.tenants (id),
    id uuid NOT NULL,
    username text NOT NULL,
    PRIMARY KEY (tenant_id, id),
    UNIQUE (tenant_id, username)
);

CREATE TABLE tenant_isolation.documents (
    tenant_id uuid NOT NULL REFERENCES tenant_isolation.tenants (id),
    id uuid NOT NULL,
    created_by uuid NOT NULL,
    title text NOT NULL,
    PRIMARY KEY (tenant_id, id),
    FOREIGN KEY (tenant_id, created_by)
        REFERENCES tenant_isolation.users (tenant_id, id)
);

CREATE FUNCTION tenant_isolation.current_tenant_id()
RETURNS uuid
LANGUAGE sql
STABLE
AS $$
    SELECT NULLIF(current_setting('app.tenant_id', true), '')::uuid;
$$;

REVOKE ALL ON FUNCTION tenant_isolation.current_tenant_id() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION tenant_isolation.current_tenant_id() TO tenant_isolation_runtime;

ALTER TABLE tenant_isolation.users ENABLE ROW LEVEL SECURITY;
ALTER TABLE tenant_isolation.users FORCE ROW LEVEL SECURITY;
ALTER TABLE tenant_isolation.documents ENABLE ROW LEVEL SECURITY;
ALTER TABLE tenant_isolation.documents FORCE ROW LEVEL SECURITY;

CREATE POLICY users_tenant_isolation ON tenant_isolation.users
AS RESTRICTIVE FOR ALL TO tenant_isolation_runtime
USING (tenant_id = tenant_isolation.current_tenant_id())
WITH CHECK (tenant_id = tenant_isolation.current_tenant_id());

CREATE POLICY documents_tenant_isolation ON tenant_isolation.documents
AS RESTRICTIVE FOR ALL TO tenant_isolation_runtime
USING (tenant_id = tenant_isolation.current_tenant_id())
WITH CHECK (tenant_id = tenant_isolation.current_tenant_id());

CREATE POLICY users_tenant_access ON tenant_isolation.users
FOR SELECT TO tenant_isolation_runtime
USING (true);

CREATE POLICY documents_tenant_access ON tenant_isolation.documents
FOR ALL TO tenant_isolation_runtime
USING (true) WITH CHECK (true);

GRANT SELECT ON tenant_isolation.users TO tenant_isolation_runtime;
GRANT SELECT, INSERT, UPDATE, DELETE ON tenant_isolation.documents TO tenant_isolation_runtime;

RESET ROLE;
