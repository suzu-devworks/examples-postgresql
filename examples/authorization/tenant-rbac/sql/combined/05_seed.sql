-- Run as a database administrator (for example, a superuser).
-- Fixed IDs make the test cases repeatable. This is a one-time seed script.
INSERT INTO app.tenants (id, name) VALUES
('10000000-0000-0000-0000-000000000001', 'Tenant A'),
('20000000-0000-0000-0000-000000000002', 'Tenant B');

INSERT INTO app.users (tenant_id, id, username) VALUES
('10000000-0000-0000-0000-000000000001', 'a0000000-0000-0000-0000-000000000001', 'alice'),
('10000000-0000-0000-0000-000000000001', 'a0000000-0000-0000-0000-000000000002', 'bob'),
('10000000-0000-0000-0000-000000000001', 'a0000000-0000-0000-0000-000000000003', 'carol'),
('20000000-0000-0000-0000-000000000002', 'b0000000-0000-0000-0000-000000000001', 'dave');

INSERT INTO app.roles (id, name, description) VALUES
('30000000-0000-0000-0000-000000000001', 'Reader', 'Read documents'),
('30000000-0000-0000-0000-000000000002', 'Editor', 'Read, create, and update documents'),
('30000000-0000-0000-0000-000000000003', 'Administrator', 'All sample permissions');

INSERT INTO app.permissions (id, name, description) VALUES
('40000000-0000-0000-0000-000000000001', 'document.read', 'Read documents'),
('40000000-0000-0000-0000-000000000002', 'document.create', 'Create documents'),
('40000000-0000-0000-0000-000000000003', 'document.update', 'Update documents'),
('40000000-0000-0000-0000-000000000004', 'document.delete', 'Delete documents'),
('40000000-0000-0000-0000-000000000005', 'user.read', 'Read users in the tenant'),
('40000000-0000-0000-0000-000000000006', 'user.role.read', 'Read role assignments in the tenant'),
('40000000-0000-0000-0000-000000000007', 'user.role.assign', 'Assign and revoke roles for other users');

INSERT INTO app.role_permissions (role_id, permission_id)
SELECT r.id, p.id
FROM app.roles AS r
JOIN app.permissions AS p ON
    (r.name = 'Reader' AND p.name IN ('document.read'))
    OR
    (r.name = 'Editor' AND p.name IN
        ('document.read', 'document.create', 'document.update'))
    OR
    (r.name = 'Administrator');

INSERT INTO app.user_roles (tenant_id, user_id, role_id) VALUES
('10000000-0000-0000-0000-000000000001', 'a0000000-0000-0000-0000-000000000001', '30000000-0000-0000-0000-000000000003'),
('10000000-0000-0000-0000-000000000001', 'a0000000-0000-0000-0000-000000000002', '30000000-0000-0000-0000-000000000001'),
('10000000-0000-0000-0000-000000000001', 'a0000000-0000-0000-0000-000000000003', '30000000-0000-0000-0000-000000000001'),
('10000000-0000-0000-0000-000000000001', 'a0000000-0000-0000-0000-000000000003', '30000000-0000-0000-0000-000000000002'),
('20000000-0000-0000-0000-000000000002', 'b0000000-0000-0000-0000-000000000001', '30000000-0000-0000-0000-000000000003');

INSERT INTO app.documents (tenant_id, id, created_by, title, content) VALUES
('10000000-0000-0000-0000-000000000001', '50000000-0000-0000-0000-000000000001',
 'a0000000-0000-0000-0000-000000000001', 'Tenant A / Alice document', 'Seed content'),
('10000000-0000-0000-0000-000000000001', '50000000-0000-0000-0000-000000000002',
 'a0000000-0000-0000-0000-000000000002', 'Tenant A / Bob document', 'Seed content'),
('20000000-0000-0000-0000-000000000002', '50000000-0000-0000-0000-000000000001',
 'b0000000-0000-0000-0000-000000000001', 'Tenant B / Dave document', 'Seed content');
