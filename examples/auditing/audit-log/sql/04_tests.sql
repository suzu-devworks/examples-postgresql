-- Run as a database administrator in demo_audit_log.
-- Each check raises an exception on failure.

TRUNCATE audit.customer_profile_logs;
TRUNCATE audit.project_logs;
TRUNCATE audit.shipment_logs;
TRUNCATE audit.shipment_change_queue;

-- Tests 1-4 and 8: Generic row images, transaction grouping, and physical
-- DELETE followed by INSERT.
BEGIN;
SET LOCAL SESSION AUTHORIZATION app_runtime;
SET LOCAL app.user_id = 'user-row-events';
INSERT INTO app.customer_profiles(id, display_name, email)
VALUES (
  '10000000-0000-0000-0000-000000000002',
  'Temporary Customer',
  'temporary@example.com'
);
UPDATE app.customer_profiles
SET display_name = 'Updated Customer'
WHERE id = '10000000-0000-0000-0000-000000000002';
DELETE FROM app.customer_profiles
WHERE id = '10000000-0000-0000-0000-000000000002';
INSERT INTO app.customer_profiles(id, display_name, email)
VALUES (
  '10000000-0000-0000-0000-000000000002',
  'Replacement Customer',
  'replacement@example.com'
);
COMMIT;

DO $$
BEGIN
  -- Tests 4 and 8: Verify transaction grouping and the physical event order.
  IF (
    SELECT COUNT(*) = 4
      AND ARRAY_AGG(operation ORDER BY log_id)
        = ARRAY['INSERT', 'UPDATE', 'DELETE', 'INSERT']::TEXT[]
      AND COUNT(DISTINCT transaction_id) = 1
      AND BOOL_AND(actor_id = 'user-row-events')
      AND BOOL_AND(database_role = 'app_runtime')
    FROM audit.customer_profile_logs
    WHERE row_id = '10000000-0000-0000-0000-000000000002'
  ) IS NOT TRUE THEN
    RAISE EXCEPTION '1-3,8: Row events were not recorded as expected';
  END IF;

  -- Test 1: INSERT records the row identifier and the after image.
  IF (
    SELECT before_image IS NULL
      AND after_image ->> 'display_name' = 'Temporary Customer'
    FROM audit.customer_profile_logs
    WHERE row_id = '10000000-0000-0000-0000-000000000002'
      AND operation = 'INSERT'
      AND log_id = (
        SELECT MIN(log_id)
        FROM audit.customer_profile_logs
        WHERE row_id = '10000000-0000-0000-0000-000000000002'
      )
  ) IS NOT TRUE THEN
    RAISE EXCEPTION '1: INSERT image is incorrect';
  END IF;

  -- Test 2: UPDATE records both before and after images.
  IF (
    SELECT before_image ->> 'display_name' = 'Temporary Customer'
      AND after_image ->> 'display_name' = 'Updated Customer'
    FROM audit.customer_profile_logs
    WHERE row_id = '10000000-0000-0000-0000-000000000002'
      AND operation = 'UPDATE'
  ) IS NOT TRUE THEN
    RAISE EXCEPTION '2: UPDATE images are incorrect';
  END IF;

  -- Test 3: DELETE records the before image and no after image.
  IF (
    SELECT before_image ->> 'display_name' = 'Updated Customer'
      AND after_image IS NULL
    FROM audit.customer_profile_logs
    WHERE row_id = '10000000-0000-0000-0000-000000000002'
      AND operation = 'DELETE'
  ) IS NOT TRUE THEN
    RAISE EXCEPTION '3: DELETE image is incorrect';
  END IF;
END;
$$;

-- Test 5: The source change and audit event roll back together.
BEGIN;
SET LOCAL SESSION AUTHORIZATION app_runtime;
INSERT INTO app.customer_profiles(id, display_name, email)
VALUES (
  '10000000-0000-0000-0000-000000000099',
  'Rolled Back Customer',
  'rollback@example.com'
);
ROLLBACK;

DO $$
BEGIN
  -- Test 5: Neither the source row nor its audit log survives the rollback.
  IF EXISTS (
    SELECT 1
    FROM audit.customer_profile_logs
    WHERE row_id = '10000000-0000-0000-0000-000000000099'
  ) THEN
    RAISE EXCEPTION '5: Audit event was not rolled back';
  END IF;

  IF EXISTS (
    SELECT 1
    FROM app.customer_profiles
    WHERE id = '10000000-0000-0000-0000-000000000099'
  ) THEN
    RAISE EXCEPTION '5: Source row was not rolled back';
  END IF;
END;
$$;

-- Test 6: Transaction-local actor context does not leak after COMMIT.
DO $$
BEGIN
  IF NULLIF(CURRENT_SETTING('app.user_id', TRUE), '') IS NOT NULL THEN
    RAISE EXCEPTION '6: Actor context leaked from the committed transaction';
  END IF;
END;
$$;

-- Test 7: The application runtime cannot access audit tables, while the audit
-- runtime can read but not modify them.
DO $$
DECLARE
  audit_table REGCLASS;
  table_privilege TEXT;
BEGIN
  -- Test 7: Verify each audit table's privileges for both runtime roles.
  FOREACH audit_table IN ARRAY ARRAY[
    'audit.customer_profile_logs'::REGCLASS,
    'audit.project_logs'::REGCLASS,
    'audit.shipment_logs'::REGCLASS
  ] LOOP
    FOREACH table_privilege IN ARRAY ARRAY[
      'SELECT', 'INSERT', 'UPDATE', 'DELETE'
    ] LOOP
      IF HAS_TABLE_PRIVILEGE('app_runtime', audit_table, table_privilege) THEN
        RAISE EXCEPTION '7: app_runtime has % on %',
          table_privilege,
          audit_table;
      END IF;
    END LOOP;

    IF NOT HAS_TABLE_PRIVILEGE('audit_runtime', audit_table, 'SELECT') THEN
      RAISE EXCEPTION '7: audit_runtime cannot read %', audit_table;
    END IF;

    FOREACH table_privilege IN ARRAY ARRAY['INSERT', 'UPDATE', 'DELETE'] LOOP
      IF HAS_TABLE_PRIVILEGE('audit_runtime', audit_table, table_privilege) THEN
        RAISE EXCEPTION '7: audit_runtime has % on %',
          table_privilege,
          audit_table;
      END IF;
    END LOOP;
  END LOOP;
END;
$$;

-- Test 9: The parent-scoped design records every physical event with its
-- parent snapshot.
BEGIN;
SET LOCAL SESSION AUTHORIZATION app_runtime;
SET LOCAL app.user_id = 'user-project';
UPDATE app.project_members
SET responsibility = 'review'
WHERE project_id = '20000000-0000-0000-0000-000000000001'
  AND id = '20000000-0000-0000-0000-000000000011';
DELETE FROM app.project_members
WHERE project_id = '20000000-0000-0000-0000-000000000001'
  AND id = '20000000-0000-0000-0000-000000000012';
INSERT INTO app.project_members(
  project_id,
  id,
  member_name,
  responsibility
)
VALUES (
  '20000000-0000-0000-0000-000000000001',
  '20000000-0000-0000-0000-000000000012',
  'Member B Replacement',
  'delivery'
);
COMMIT;

DO $$
BEGIN
  -- Test 9: Every physical row change shares the same parent snapshot.
  IF (
    SELECT COUNT(*) = 3
      AND COUNT(DISTINCT project_id) = 1
      AND BOOL_AND(JSONB_TYPEOF(parent_snapshot) = 'object')
      AND BOOL_AND(parent_snapshot ->> 'project' IS NOT NULL)
      AND BOOL_AND(actor_id = 'user-project')
    FROM audit.project_logs
  ) IS NOT TRUE THEN
    RAISE EXCEPTION 'Parent snapshots were not recorded as expected';
  END IF;
END;
$$;

-- Tests 10-11: Deferred triggers retain the first snapshot and one final
-- aggregate with DEFERRABLE INITIALLY DEFERRED, combining multiple parent and
-- child changes into one event at transaction completion.
BEGIN;
SET LOCAL SESSION AUTHORIZATION app_runtime;
SET LOCAL app.user_id = 'user-shipment';
DELETE FROM app.shipment_items
WHERE shipment_id = '30000000-0000-0000-0000-000000000001';
INSERT INTO app.shipment_items(shipment_id, item_code, quantity)
VALUES
  ('30000000-0000-0000-0000-000000000001', 'ITEM-C', 3),
  ('30000000-0000-0000-0000-000000000001', 'ITEM-D', 4);
UPDATE app.shipments
SET status = 'dispatched'
WHERE id = '30000000-0000-0000-0000-000000000001';
COMMIT;

DO $$
BEGIN
  -- Tests 10-11: Verify one aggregate and its final committed snapshot.
  IF (SELECT COUNT(*) FROM audit.shipment_logs) <> 1
    OR NOT EXISTS (
      SELECT 1
      FROM audit.shipment_logs
      WHERE (before_snapshot -> 'items') @> '[{"item_code":"ITEM-A"}]'::JSONB
        AND (before_snapshot -> 'items') @> '[{"item_code":"ITEM-B"}]'::JSONB
        AND (after_snapshot -> 'items') @> '[{"item_code":"ITEM-C"}]'::JSONB
        AND (after_snapshot -> 'items') @> '[{"item_code":"ITEM-D"}]'::JSONB
        AND NOT ((after_snapshot -> 'items') @> '[{"item_code":"ITEM-A"}]'::JSONB)
        AND actor_id = 'user-shipment'
    ) THEN
    RAISE EXCEPTION '10-11: Deferred shipment aggregate is incorrect';
  END IF;
END;
$$;

-- Test 12: Making constraints immediate creates one event per explicit flush,
-- without duplicate events for the other queued row triggers. Each
-- SET CONSTRAINTS ALL IMMEDIATE flush finalizes the pending changes and starts
-- a new event; this is an explicit boundary, not a duplicate or missing event.
TRUNCATE audit.shipment_logs;
TRUNCATE audit.shipment_change_queue;

BEGIN;
SET LOCAL SESSION AUTHORIZATION app_runtime;
SET CONSTRAINTS ALL IMMEDIATE;
INSERT INTO app.shipment_items(shipment_id, item_code, quantity)
VALUES (
  '30000000-0000-0000-0000-000000000001',
  'ITEM-E',
  5
);
UPDATE app.shipments
SET status = 'delivered'
WHERE id = '30000000-0000-0000-0000-000000000001';
COMMIT;

DO $$
BEGIN
  -- Test 12: Immediate constraints create one event per explicit flush.
  IF (SELECT COUNT(*) FROM audit.shipment_logs) <> 2 THEN
    RAISE EXCEPTION '12: Immediate constraints produced duplicate or missing events';
  END IF;

  IF EXISTS (SELECT 1 FROM audit.shipment_change_queue) THEN
    RAISE EXCEPTION '12: Immediate constraints left queued changes';
  END IF;
END;
$$;

-- Test 13: A newly attached quarter receives subsequent rows without changing
-- the parent-table insert statement.
SET ROLE audit_owner;

DO $$
DECLARE
  current_quarter TIMESTAMPTZ := DATE_TRUNC('quarter', CURRENT_TIMESTAMP);
  next_quarter TIMESTAMPTZ := current_quarter + INTERVAL '3 months';
  next_partition_name NAME :=
    'customer_profile_logs_'
      || TO_CHAR(next_quarter, 'YYYY"_q"Q');
BEGIN
  EXECUTE FORMAT(
    'CREATE TABLE audit.%I PARTITION OF audit.customer_profile_logs '
    'FOR VALUES FROM (%L) TO (%L)',
    next_partition_name,
    next_quarter,
    next_quarter + INTERVAL '3 months'
  );

  INSERT INTO audit.customer_profile_logs(
    occurred_at,
    schema_name,
    table_name,
    row_id,
    operation,
    before_image,
    after_image,
    transaction_id,
    actor_id,
    database_role
  )
  VALUES
    (
      current_quarter,
      'app',
      'customer_profiles',
      'partition-current',
      'INSERT',
      NULL,
      '{"id":"partition-current"}'::JSONB,
      pg_current_xact_id(),
      'partition-test',
      'audit_owner'
    ),
    (
      next_quarter,
      'app',
      'customer_profiles',
      'partition-next',
      'INSERT',
      NULL,
      '{"id":"partition-next"}'::JSONB,
      pg_current_xact_id(),
      'partition-test',
      'audit_owner'
    );

  -- Test 13: The current and next quarters route to different partitions.
  IF (
    SELECT COUNT(DISTINCT tableoid) = 2
    FROM audit.customer_profile_logs
    WHERE row_id IN ('partition-current', 'partition-next')
  ) IS NOT TRUE THEN
    RAISE EXCEPTION '13: Parent-table insert did not route rows by quarter';
  END IF;

  IF (SELECT tableoid::REGCLASS
      FROM audit.customer_profile_logs
      WHERE row_id = 'partition-next'
    ) <> FORMAT('audit.%I', next_partition_name)::REGCLASS THEN
    RAISE EXCEPTION '13: New partition did not receive the next-quarter row';
  END IF;

  DELETE FROM audit.customer_profile_logs
  WHERE row_id IN ('partition-current', 'partition-next');

  EXECUTE FORMAT(
    'ALTER TABLE audit.customer_profile_logs DETACH PARTITION audit.%I',
    next_partition_name
  );
  EXECUTE FORMAT('DROP TABLE audit.%I', next_partition_name);
END;
$$;

RESET ROLE;

-- Test 14: Historical data can be removed by detaching a partition, not row
-- deletion.
SET ROLE audit_owner;

INSERT INTO audit.customer_profile_logs(
  occurred_at,
  schema_name,
  table_name,
  row_id,
  operation,
  before_image,
  after_image,
  transaction_id,
  actor_id,
  database_role
)
VALUES (
  '2000-01-15 00:00:00+00',
  'app',
  'customer_profiles',
  'retention-example',
  'DELETE',
  '{"id":"retention-example"}'::JSONB,
  NULL,
  pg_current_xact_id(),
  'retention-job',
  'audit_owner'
);

ALTER TABLE audit.customer_profile_logs
  DETACH PARTITION audit.customer_profile_logs_2000_q1;

DO $$
BEGIN
  -- Test 14: Detaching the historical partition removes its row from the parent.
  IF EXISTS (
    SELECT 1
    FROM audit.customer_profile_logs
    WHERE row_id = 'retention-example'
  ) THEN
    RAISE EXCEPTION '14: Historical partition was not detached';
  END IF;
END;
$$;

DROP TABLE audit.customer_profile_logs_2000_q1;

RESET ROLE;

\echo 'All audit-log tests completed successfully.'
