-- Run as a database administrator after 01_role.sql.
\set ON_ERROR_STOP on

CREATE SCHEMA app AUTHORIZATION app_owner;
REVOKE ALL ON SCHEMA app FROM PUBLIC;
GRANT USAGE ON SCHEMA app TO app_runtime;

SET ROLE app_owner;

-- The application sets the authenticated tenant at transaction start.
-- A missing context returns NULL and denies access through every policy.
CREATE FUNCTION app.get_current_tenant_id () returns UUID language sql stable AS $$
  SELECT nullif(current_setting('app.tenant_id', true), '')::uuid;
$$;

REVOKE ALL ON FUNCTION app.get_current_tenant_id() FROM PUBLIC;

-- Tables
CREATE TABLE app.tenants (id UUID PRIMARY KEY DEFAULT GEN_RANDOM_UUID(), name TEXT NOT NULL);

CREATE TABLE app.spaces (
  id UUID PRIMARY KEY DEFAULT GEN_RANDOM_UUID(),
  name TEXT NOT NULL,
  created_by UUID NOT NULL DEFAULT app.get_current_tenant_id () REFERENCES app.tenants (id),
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE TABLE app.role_permissions (
  role TEXT NOT NULL,
  permission TEXT NOT NULL, -- read /create / update / manage_members
  PRIMARY KEY (role, permission)
);

CREATE TABLE app.space_members (
  space_id UUID NOT NULL REFERENCES app.spaces (id),
  tenant_id UUID NOT NULL REFERENCES app.tenants (id),
  role TEXT NOT NULL,
  status TEXT NOT NULL DEFAULT 'active' CHECK (status IN ('invited', 'active', 'left')),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  PRIMARY KEY (space_id, tenant_id)
);

CREATE INDEX ON app.space_members (tenant_id, status);

CREATE TABLE app.entries (
  id UUID PRIMARY KEY DEFAULT GEN_RANDOM_UUID(),
  space_id UUID NOT NULL REFERENCES app.spaces (id),
  created_by_tenant UUID NOT NULL DEFAULT app.get_current_tenant_id () REFERENCES app.tenants (id),
  updated_by_tenant UUID,
  title TEXT NOT NULL,
  payload JSONB NOT NULL DEFAULT '{}'::JSONB,
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX ON app.entries (space_id, updated_at DESC);

-- Centralize policy decisions in this SECURITY DEFINER function.
-- It bypasses space_members RLS to avoid recursive policy evaluation.
CREATE FUNCTION app.find_permitted_space_ids (perm TEXT) returns setof UUID language sql stable security definer rows 10
SET
  search_path = pg_temp,
  app AS $$
  SELECT sm.space_id
  FROM app.space_members AS sm
  INNER JOIN app.role_permissions AS rp ON rp.role = sm.role
  WHERE sm.tenant_id = app.get_current_tenant_id()
  AND sm.status = 'active'
  AND rp.permission = perm;
$$;

REVOKE ALL ON FUNCTION app.find_permitted_space_ids(text) FROM PUBLIC;

-- Triggers
-- Add the space creator as an administrator.
CREATE FUNCTION app.add_space_creator_as_admin () returns trigger language plpgsql security definer
SET
  search_path = pg_temp,
  app AS $$
BEGIN
  INSERT INTO app.space_members (space_id, tenant_id, role)
  VALUES (NEW.id, NEW.created_by, 'admin');
  RETURN NEW;
END $$;

CREATE TRIGGER spaces_add_creator_as_admin
AFTER INSERT ON app.spaces FOR EACH ROW
EXECUTE FUNCTION app.add_space_creator_as_admin ();

-- Keep at least one active administrator. Lock the space before counting so
-- concurrent member changes are serialized at READ COMMITTED.
CREATE FUNCTION app.ensure_space_has_admin () returns trigger language plpgsql security definer
SET
  search_path = pg_temp,
  app AS $$
BEGIN
  PERFORM 1 FROM app.spaces WHERE id = OLD.space_id FOR UPDATE;
  IF NOT EXISTS(SELECT 1 FROM app.space_members
                WHERE space_id = OLD.space_id
                AND role = 'admin' AND status = 'active') THEN
    RAISE EXCEPTION 'スペース % の有効な admin が0人になる変更はできません', OLD.space_id
      USING ERRCODE = 'check_violation';
  END IF;
  RETURN NULL;
END $$;

CREATE TRIGGER space_members_ensure_admin
AFTER UPDATE OR DELETE ON app.space_members FOR EACH ROW WHEN (
  old.role = 'admin'
  AND old.status = 'active'
)
EXECUTE FUNCTION app.ensure_space_has_admin ();

-- Record the tenant that updated an entry.
CREATE FUNCTION app.set_entry_update_info () returns trigger language plpgsql AS $$
BEGIN
  NEW.updated_by_tenant := app.get_current_tenant_id();
  NEW.updated_at := now();
  RETURN NEW;
END;
$$;

CREATE TRIGGER entries_set_updated_by_tenant
BEFORE UPDATE ON app.entries FOR EACH ROW
EXECUTE FUNCTION app.set_entry_update_info ();

-- Row-level security. FORCE RLS is intentionally omitted so SECURITY DEFINER
-- functions owned by app_owner can read policy source tables.
ALTER TABLE app.spaces enable ROW level security;

ALTER TABLE app.space_members enable ROW level security;

ALTER TABLE app.entries enable ROW level security;

ALTER TABLE app.tenants enable ROW level security;

-- Tenants are readable for name resolution.
CREATE POLICY tenants_select ON app.tenants FOR
SELECT
  USING (TRUE);

-- The creator condition allows INSERT ... RETURNING before the trigger adds
-- the creator membership.
CREATE POLICY spaces_select ON app.spaces FOR
SELECT
  USING (
    id = ANY (
      ARRAY(
        SELECT
          app.find_permitted_space_ids ('read')
      )
    )
    OR created_by = app.get_current_tenant_id ()
  );

CREATE POLICY spaces_insert ON app.spaces FOR insert
WITH
  CHECK (created_by = app.get_current_tenant_id ());

CREATE POLICY spaces_update ON app.spaces
FOR UPDATE
  USING (
    id = ANY (
      ARRAY(
        SELECT
          app.find_permitted_space_ids ('manage_members')
      )
    )
    OR created_by = app.get_current_tenant_id ()
  )
WITH
  CHECK (
    id = ANY (
      ARRAY(
        SELECT
          app.find_permitted_space_ids ('manage_members')
      )
    )
    OR created_by = app.get_current_tenant_id ()
  );

-- Members are changed through status updates rather than physical deletion.
CREATE POLICY members_select ON app.space_members FOR
SELECT
  USING (
    space_id = ANY (
      ARRAY(
        SELECT
          app.find_permitted_space_ids ('read')
      )
    )
  );

CREATE POLICY members_insert ON app.space_members FOR insert
WITH
  CHECK (
    space_id = ANY (
      ARRAY(
        SELECT
          app.find_permitted_space_ids ('manage_members')
      )
    )
  );

CREATE POLICY members_update ON app.space_members
FOR UPDATE
  USING (
    space_id = ANY (
      ARRAY(
        SELECT
          app.find_permitted_space_ids ('manage_members')
      )
    )
  )
WITH
  CHECK (
    space_id = ANY (
      ARRAY(
        SELECT
          app.find_permitted_space_ids ('manage_members')
      )
    )
  );

-- entries
CREATE POLICY entries_select ON app.entries FOR
SELECT
  USING (
    space_id = ANY (
      ARRAY(
        SELECT
          app.find_permitted_space_ids ('read')
      )
    )
  );

CREATE POLICY entries_insert ON app.entries FOR insert
WITH
  CHECK (
    space_id = ANY (
      ARRAY(
        SELECT
          app.find_permitted_space_ids ('create')
      )
    )
    AND created_by_tenant = app.get_current_tenant_id ()
  );

CREATE POLICY entries_update ON app.entries
FOR UPDATE
  USING (
    space_id = ANY (
      ARRAY(
        SELECT
          app.find_permitted_space_ids ('update')
      )
    )
  )
WITH
  CHECK (
    space_id = ANY (
      ARRAY(
        SELECT
          app.find_permitted_space_ids ('update')
      )
    )
  );

-- Creators can delete while active. Administrators can delete according to
-- either the delete_any or delete_orphaned permission.
CREATE POLICY entries_delete ON app.entries FOR delete USING (
  space_id = ANY (
    ARRAY(
      SELECT
        app.find_permitted_space_ids ('read')
    )
  )
  AND (
    created_by_tenant = app.get_current_tenant_id ()
    OR space_id = ANY (
      ARRAY(
        SELECT
          app.find_permitted_space_ids ('delete_any')
      )
    )
    OR (
      space_id = ANY (
        ARRAY(
          SELECT
            app.find_permitted_space_ids ('delete_orphaned')
        )
      )
      AND NOT EXISTS (
        SELECT
          1
        FROM
          app.space_members AS m
        WHERE
          m.space_id = entries.space_id
          AND m.tenant_id = entries.created_by_tenant
          AND m.status = 'active'
      )
    )
  )
);

-- Grants, including column-level UPDATE grants.
GRANT USAGE ON SCHEMA app TO app_runtime;

GRANT
EXECUTE ON function app.get_current_tenant_id () TO app_runtime;

GRANT
EXECUTE ON function app.find_permitted_space_ids (TEXT) TO app_runtime;

GRANT
SELECT
  ON app.tenants TO app_runtime;

GRANT
SELECT
,
  insert ON app.spaces TO app_runtime;

GRANT
UPDATE (name) ON app.spaces TO app_runtime;

GRANT
SELECT
,
  insert ON app.space_members TO app_runtime;

GRANT
UPDATE (role, status, updated_at) ON app.space_members TO app_runtime;

GRANT
SELECT
,
  insert,
  delete ON app.entries TO app_runtime;

-- Protect the columns used for authorization decisions.
GRANT
UPDATE (title, payload) ON app.entries TO app_runtime;

RESET ROLE;