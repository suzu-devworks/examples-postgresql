-- Run once as a database administrator after 03_rebac-schema.sql.

INSERT INTO app.tenants(id, name)
VALUES
  ('aaaaaaaa-0000-0000-0000-000000000000', 'Tenant A'),
  ('bbbbbbbb-0000-0000-0000-000000000000', 'Tenant B'),
  ('cccccccc-0000-0000-0000-000000000000', 'Tenant C'),
  ('dddddddd-0000-0000-0000-000000000000', 'Tenant D');

INSERT INTO app.role_permissions(role, permission)
VALUES
  ('admin', 'read'),
  ('admin', 'create'),
  ('admin', 'update'),
  ('admin', 'manage_members'),
  ('editor', 'read'),
  ('editor', 'create'),
  ('editor', 'update'),
  ('viewer', 'read'),
  ('admin', 'delete_orphaned');
