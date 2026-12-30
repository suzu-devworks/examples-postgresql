-- Run as a database administrator in demo_audit_log.
SET ROLE app_owner;

INSERT INTO app.customer_profiles(id, display_name, email)
VALUES (
  '10000000-0000-0000-0000-000000000001',
  'Initial Customer',
  'customer@example.com'
);

INSERT INTO app.customer_contacts(contact_code, customer_id, channel, address)
VALUES (
  'primary-email',
  '10000000-0000-0000-0000-000000000001',
  'email',
  'primary@example.com'
);

INSERT INTO app.projects(id, name, status)
VALUES (
  '20000000-0000-0000-0000-000000000001',
  'Audit Example',
  'active'
);

INSERT INTO app.project_members(
  project_id,
  id,
  member_name,
  responsibility
)
VALUES
  (
    '20000000-0000-0000-0000-000000000001',
    '20000000-0000-0000-0000-000000000011',
    'Member A',
    'analysis'
  ),
  (
    '20000000-0000-0000-0000-000000000001',
    '20000000-0000-0000-0000-000000000012',
    'Member B',
    'implementation'
  );

INSERT INTO app.shipments(id, destination, status)
VALUES (
  '30000000-0000-0000-0000-000000000001',
  'Tokyo',
  'preparing'
);

INSERT INTO app.shipment_items(shipment_id, item_code, quantity)
VALUES
  ('30000000-0000-0000-0000-000000000001', 'ITEM-A', 1),
  ('30000000-0000-0000-0000-000000000001', 'ITEM-B', 2);

RESET ROLE;
