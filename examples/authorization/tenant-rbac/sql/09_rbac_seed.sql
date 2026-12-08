-- Run once after 06_rbac_tables.sql and before running RBAC tests.
INSERT INTO app.roles (id, name, description) VALUES
('30000000-0000-0000-0000-000000000001', 'Reader', 'Read documents'),
('30000000-0000-0000-0000-000000000002', 'Editor', 'Read, create, and update documents'),
('30000000-0000-0000-0000-000000000003', 'Administrator', 'All sample permissions');

INSERT INTO app.permissions (id, name, description) VALUES
('40000000-0000-0000-0000-000000000001', 'document.read', 'Read documents'),
('40000000-0000-0000-0000-000000000002', 'document.create', 'Create documents'),
('40000000-0000-0000-0000-000000000003', 'document.update', 'Update documents'),
('40000000-0000-0000-0000-000000000004', 'document.delete', 'Delete documents'),
('40000000-0000-0000-0000-000000000005', 'user.read', 'Read users'),
('40000000-0000-0000-0000-000000000006', 'user.role.read', 'Read all role assignments in tenant'),
('40000000-0000-0000-0000-000000000007', 'user.role.assign', 'Assign or remove roles for other users');

-- Reader
INSERT INTO app.role_permissions (role_id, permission_id)
SELECT '30000000-0000-0000-0000-000000000001', id
FROM app.permissions WHERE name = 'document.read';

-- Editor
INSERT INTO app.role_permissions (role_id, permission_id)
SELECT '30000000-0000-0000-0000-000000000002', id
FROM app.permissions
WHERE name IN ('document.read', 'document.create', 'document.update');

-- Administrator: every permission defined above.
INSERT INTO app.role_permissions (role_id, permission_id)
SELECT '30000000-0000-0000-0000-000000000003', id
FROM app.permissions;

INSERT INTO app.user_roles (tenant_id, user_id, role_id) VALUES
-- Tenant A: Alice = Administrator
('00000000-0000-0000-0000-000000000001', '10000000-0000-0000-0000-000000000001',
 '30000000-0000-0000-0000-000000000003'),
-- Tenant A: Bob = Reader
('00000000-0000-0000-0000-000000000001', '10000000-0000-0000-0000-000000000002',
 '30000000-0000-0000-0000-000000000001'),
-- Tenant A: Carol = Reader + Editor
('00000000-0000-0000-0000-000000000001', '10000000-0000-0000-0000-000000000003',
 '30000000-0000-0000-0000-000000000001'),
('00000000-0000-0000-0000-000000000001', '10000000-0000-0000-0000-000000000003',
 '30000000-0000-0000-0000-000000000002'),
-- Tenant B: Dave = Administrator (same user UUID as Alice, different tenant)
('00000000-0000-0000-0000-000000000002', '10000000-0000-0000-0000-000000000001',
 '30000000-0000-0000-0000-000000000003');
