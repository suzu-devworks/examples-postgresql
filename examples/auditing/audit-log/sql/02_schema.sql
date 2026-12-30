-- Run as a database administrator in demo_audit_log.
CREATE SCHEMA app AUTHORIZATION app_owner;
REVOKE ALL ON SCHEMA app FROM PUBLIC;
GRANT USAGE ON SCHEMA app TO audit_owner;

CREATE SCHEMA audit AUTHORIZATION audit_owner;
REVOKE ALL ON SCHEMA audit FROM PUBLIC;
GRANT USAGE ON SCHEMA audit TO app_owner;

SET ROLE app_owner;

CREATE TABLE app.customer_profiles(
  id UUID PRIMARY KEY,
  display_name TEXT NOT NULL,
  email TEXT NOT NULL
);

CREATE TABLE app.customer_contacts(
  contact_code TEXT PRIMARY KEY,
  customer_id UUID NOT NULL REFERENCES app.customer_profiles(id),
  channel TEXT NOT NULL,
  address TEXT NOT NULL
);

GRANT SELECT ON app.customer_profiles, app.customer_contacts TO audit_owner;

RESET ROLE;
SET ROLE audit_owner;

CREATE TABLE audit.customer_profile_logs(
  log_id BIGINT GENERATED ALWAYS AS IDENTITY,
  occurred_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
  schema_name NAME NOT NULL,
  table_name NAME NOT NULL,
  row_id TEXT NOT NULL,
  operation TEXT NOT NULL CHECK (operation IN ('INSERT', 'UPDATE', 'DELETE')),
  before_image JSONB,
  after_image JSONB,
  transaction_id XID8 NOT NULL,
  actor_id TEXT,
  database_role NAME NOT NULL,
  PRIMARY KEY (log_id, occurred_at)
)
PARTITION BY RANGE (occurred_at);

CREATE TABLE audit.customer_profile_logs_2000_q1
PARTITION OF audit.customer_profile_logs
FOR VALUES FROM ('2000-01-01') TO ('2000-04-01');

DO $$
DECLARE
  partition_start TIMESTAMPTZ := DATE_TRUNC('quarter', CURRENT_TIMESTAMP);
BEGIN
  EXECUTE FORMAT(
    'CREATE TABLE audit.%I PARTITION OF audit.customer_profile_logs '
    'FOR VALUES FROM (%L) TO (%L)',
    'customer_profile_logs_'
      || TO_CHAR(partition_start, 'YYYY"_q"Q'),
    partition_start,
    partition_start + INTERVAL '3 months'
  );
END;
$$;

CREATE FUNCTION audit.record_row_change()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path = pg_catalog, app, audit
  AS $$
DECLARE
  before_row JSONB;
  after_row JSONB;
  target_table REGCLASS := TG_ARGV[0]::REGCLASS;
BEGIN
  IF TG_OP IN ('UPDATE', 'DELETE') THEN
    before_row := TO_JSONB(OLD);
  END IF;

  IF TG_OP IN ('INSERT', 'UPDATE') THEN
    after_row := TO_JSONB(NEW);
  END IF;

  EXECUTE FORMAT(
    'INSERT INTO %s ('
    'schema_name, table_name, row_id, operation, before_image, '
    'after_image, transaction_id, actor_id, database_role'
    ') VALUES ($1, $2, $3, $4, $5, $6, pg_current_xact_id(), $7, $8)',
    target_table
  )
  USING
    TG_TABLE_SCHEMA,
    TG_TABLE_NAME,
    COALESCE(after_row ->> TG_ARGV[1], before_row ->> TG_ARGV[1]),
    TG_OP,
    before_row,
    after_row,
    NULLIF(CURRENT_SETTING('app.user_id', TRUE), ''),
    SESSION_USER;

  RETURN NULL;
END;
$$;

REVOKE ALL ON FUNCTION audit.record_row_change() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION audit.record_row_change() TO app_owner;

RESET ROLE;
SET ROLE app_owner;

CREATE TRIGGER customer_profiles_audit
AFTER INSERT OR UPDATE OR DELETE ON app.customer_profiles
FOR EACH ROW
EXECUTE FUNCTION audit.record_row_change('audit.customer_profile_logs', 'id');

CREATE TRIGGER customer_contacts_audit
AFTER INSERT OR UPDATE OR DELETE ON app.customer_contacts
FOR EACH ROW
EXECUTE FUNCTION audit.record_row_change('audit.customer_profile_logs', 'contact_code');

CREATE TABLE app.projects(
  id UUID PRIMARY KEY,
  name TEXT NOT NULL,
  status TEXT NOT NULL
);

CREATE TABLE app.project_members(
  project_id UUID NOT NULL REFERENCES app.projects(id) ON DELETE CASCADE,
  id UUID NOT NULL,
  member_name TEXT NOT NULL,
  responsibility TEXT NOT NULL,
  PRIMARY KEY (project_id, id)
);

GRANT SELECT ON app.projects, app.project_members TO audit_owner;

RESET ROLE;
SET ROLE audit_owner;

CREATE TABLE audit.project_logs(
  log_id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  occurred_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
  project_id UUID NOT NULL,
  changed_table NAME NOT NULL,
  operation TEXT NOT NULL CHECK (operation IN ('INSERT', 'UPDATE', 'DELETE')),
  before_row JSONB,
  after_row JSONB,
  parent_snapshot JSONB NOT NULL,
  transaction_id XID8 NOT NULL,
  actor_id TEXT,
  database_role NAME NOT NULL
);

CREATE FUNCTION audit.build_project_snapshot(p_project_id UUID)
  RETURNS JSONB
  LANGUAGE sql
  STABLE
  SECURITY DEFINER
  SET search_path = pg_catalog, app, audit
  AS $$
  SELECT JSONB_BUILD_OBJECT(
    'project',
    (
      SELECT TO_JSONB(projects)
      FROM app.projects AS projects
      WHERE id = p_project_id
    ),
    'members',
    COALESCE(
      (
        SELECT JSONB_AGG(TO_JSONB(project_members) ORDER BY id)
        FROM app.project_members AS project_members
        WHERE project_id = p_project_id
      ),
      '[]'::JSONB
    )
  );
$$;

REVOKE ALL ON FUNCTION audit.build_project_snapshot(UUID) FROM PUBLIC;

CREATE FUNCTION audit.record_project_snapshot()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path = pg_catalog, app, audit
  AS $$
DECLARE
  project_id UUID;
  before_row JSONB;
  after_row JSONB;
BEGIN
  IF TG_TABLE_NAME = 'projects' THEN
    project_id := CASE WHEN TG_OP = 'DELETE' THEN OLD.id ELSE NEW.id END;
  ELSIF TG_TABLE_NAME = 'project_members' THEN
    project_id := CASE WHEN TG_OP = 'DELETE' THEN OLD.project_id ELSE NEW.project_id END;
  ELSE
    RAISE EXCEPTION 'Unsupported project audit table: %', TG_TABLE_NAME;
  END IF;

  IF TG_OP IN ('UPDATE', 'DELETE') THEN
    before_row := TO_JSONB(OLD);
  END IF;

  IF TG_OP IN ('INSERT', 'UPDATE') THEN
    after_row := TO_JSONB(NEW);
  END IF;

  INSERT INTO audit.project_logs(
    project_id,
    changed_table,
    operation,
    before_row,
    after_row,
    parent_snapshot,
    transaction_id,
    actor_id,
    database_role
  )
  VALUES (
    project_id,
    TG_TABLE_NAME,
    TG_OP,
    before_row,
    after_row,
    audit.build_project_snapshot(project_id),
    pg_current_xact_id(),
    NULLIF(CURRENT_SETTING('app.user_id', TRUE), ''),
    SESSION_USER
  );

  RETURN NULL;
END;
$$;

REVOKE ALL ON FUNCTION audit.record_project_snapshot() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION audit.record_project_snapshot() TO app_owner;

RESET ROLE;
SET ROLE app_owner;

CREATE TRIGGER projects_snapshot_audit
AFTER INSERT OR UPDATE OR DELETE ON app.projects
FOR EACH ROW
EXECUTE FUNCTION audit.record_project_snapshot();

CREATE TRIGGER project_members_snapshot_audit
AFTER INSERT OR UPDATE OR DELETE ON app.project_members
FOR EACH ROW
EXECUTE FUNCTION audit.record_project_snapshot();

CREATE TABLE app.shipments(
  id UUID PRIMARY KEY,
  destination TEXT NOT NULL,
  status TEXT NOT NULL
);

CREATE TABLE app.shipment_items(
  shipment_id UUID NOT NULL REFERENCES app.shipments(id) ON DELETE CASCADE,
  item_code TEXT NOT NULL,
  quantity INTEGER NOT NULL CHECK (quantity > 0),
  PRIMARY KEY (shipment_id, item_code)
);

GRANT SELECT ON app.shipments, app.shipment_items TO audit_owner;

RESET ROLE;
SET ROLE audit_owner;

CREATE TABLE audit.shipment_change_queue(
  transaction_id XID8 NOT NULL,
  shipment_id UUID NOT NULL,
  before_snapshot JSONB,
  queued_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
  PRIMARY KEY (transaction_id, shipment_id)
);

CREATE TABLE audit.shipment_logs(
  log_id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  occurred_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
  shipment_id UUID NOT NULL,
  before_snapshot JSONB,
  after_snapshot JSONB NOT NULL,
  transaction_id XID8 NOT NULL,
  actor_id TEXT,
  database_role NAME NOT NULL
);

CREATE FUNCTION audit.build_shipment_snapshot(p_shipment_id UUID)
  RETURNS JSONB
  LANGUAGE sql
  STABLE
  SECURITY DEFINER
  SET search_path = pg_catalog, app, audit
  AS $$
  SELECT JSONB_BUILD_OBJECT(
    'shipment',
    (
      SELECT TO_JSONB(shipments)
      FROM app.shipments AS shipments
      WHERE id = p_shipment_id
    ),
    'items',
    COALESCE(
      (
        SELECT JSONB_AGG(TO_JSONB(shipment_items) ORDER BY item_code)
        FROM app.shipment_items AS shipment_items
        WHERE shipment_id = p_shipment_id
      ),
      '[]'::JSONB
    )
  );
$$;

REVOKE ALL ON FUNCTION audit.build_shipment_snapshot(UUID) FROM PUBLIC;

CREATE FUNCTION audit.queue_shipment_change()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path = pg_catalog, app, audit
  AS $$
DECLARE
  v_shipment_id UUID;
BEGIN
  IF TG_TABLE_NAME = 'shipments' THEN
    v_shipment_id := CASE WHEN TG_OP = 'DELETE' THEN OLD.id ELSE NEW.id END;
  ELSIF TG_TABLE_NAME = 'shipment_items' THEN
    v_shipment_id := CASE
      WHEN TG_OP = 'DELETE' THEN OLD.shipment_id
      ELSE NEW.shipment_id
    END;
  ELSE
    RAISE EXCEPTION 'Unsupported shipment audit table: %', TG_TABLE_NAME;
  END IF;

  INSERT INTO audit.shipment_change_queue(
    transaction_id,
    shipment_id,
    before_snapshot
  )
  VALUES (
    pg_current_xact_id(),
    v_shipment_id,
    audit.build_shipment_snapshot(v_shipment_id)
  )
  ON CONFLICT (transaction_id, shipment_id) DO NOTHING;

  RETURN CASE WHEN TG_OP = 'DELETE' THEN OLD ELSE NEW END;
END;
$$;

REVOKE ALL ON FUNCTION audit.queue_shipment_change() FROM PUBLIC;

CREATE FUNCTION audit.finalize_shipment_change()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path = pg_catalog, app, audit
  AS $$
DECLARE
  v_shipment_id UUID;
  old_snapshot JSONB;
BEGIN
  IF TG_TABLE_NAME = 'shipments' THEN
    v_shipment_id := CASE WHEN TG_OP = 'DELETE' THEN OLD.id ELSE NEW.id END;
  ELSIF TG_TABLE_NAME = 'shipment_items' THEN
    v_shipment_id := CASE
      WHEN TG_OP = 'DELETE' THEN OLD.shipment_id
      ELSE NEW.shipment_id
    END;
  ELSE
    RAISE EXCEPTION 'Unsupported shipment audit table: %', TG_TABLE_NAME;
  END IF;

  DELETE FROM audit.shipment_change_queue
  WHERE transaction_id = pg_current_xact_id()
    AND shipment_id = v_shipment_id
  RETURNING before_snapshot INTO old_snapshot;

  IF NOT FOUND THEN
    RETURN NULL;
  END IF;

  INSERT INTO audit.shipment_logs(
    shipment_id,
    before_snapshot,
    after_snapshot,
    transaction_id,
    actor_id,
    database_role
  )
  VALUES (
    v_shipment_id,
    old_snapshot,
    audit.build_shipment_snapshot(v_shipment_id),
    pg_current_xact_id(),
    NULLIF(CURRENT_SETTING('app.user_id', TRUE), ''),
    SESSION_USER
  );

  RETURN NULL;
END;
$$;

REVOKE ALL ON FUNCTION audit.finalize_shipment_change() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION audit.queue_shipment_change() TO app_owner;
GRANT EXECUTE ON FUNCTION audit.finalize_shipment_change() TO app_owner;

RESET ROLE;
SET ROLE app_owner;

CREATE TRIGGER shipments_queue_audit
BEFORE INSERT OR UPDATE OR DELETE ON app.shipments
FOR EACH ROW
EXECUTE FUNCTION audit.queue_shipment_change();

CREATE CONSTRAINT TRIGGER shipments_finalize_audit
AFTER INSERT OR UPDATE OR DELETE ON app.shipments
DEFERRABLE INITIALLY DEFERRED
FOR EACH ROW
EXECUTE FUNCTION audit.finalize_shipment_change();

CREATE TRIGGER shipment_items_queue_audit
BEFORE INSERT OR UPDATE OR DELETE ON app.shipment_items
FOR EACH ROW
EXECUTE FUNCTION audit.queue_shipment_change();

CREATE CONSTRAINT TRIGGER shipment_items_finalize_audit
AFTER INSERT OR UPDATE OR DELETE ON app.shipment_items
DEFERRABLE INITIALLY DEFERRED
FOR EACH ROW
EXECUTE FUNCTION audit.finalize_shipment_change();

GRANT USAGE ON SCHEMA app TO app_runtime;
GRANT SELECT, INSERT, UPDATE, DELETE
ON app.customer_profiles, app.customer_contacts, app.projects, app.project_members,
  app.shipments, app.shipment_items
TO app_runtime;

RESET ROLE;
SET ROLE audit_owner;

GRANT USAGE ON SCHEMA audit TO audit_runtime;
GRANT SELECT
ON audit.customer_profile_logs, audit.project_logs, audit.shipment_logs
TO audit_runtime;

RESET ROLE;
