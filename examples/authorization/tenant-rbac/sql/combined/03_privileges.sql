-- Run as a database administrator or an appropriately privileged owner.
REVOKE ALL ON ALL TABLES IN SCHEMA app FROM PUBLIC;
REVOKE ALL ON ALL TABLES IN SCHEMA app FROM app_runtime;

GRANT SELECT ON app.users TO app_runtime;
GRANT SELECT, INSERT, DELETE ON app.user_roles TO app_runtime;
GRANT SELECT, INSERT, UPDATE, DELETE ON app.documents TO app_runtime;

GRANT SELECT ON app.roles, app.permissions, app.role_permissions
    TO app_runtime;

-- app_runtime intentionally receives no privileges on app.tenants.
-- app_runtime intentionally receives no UPDATE privilege on app.user_roles.
