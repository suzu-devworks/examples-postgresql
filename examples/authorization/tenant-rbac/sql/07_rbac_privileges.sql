REVOKE ALL ON app.roles, app.permissions, app.role_permissions, app.user_roles FROM PUBLIC;
REVOKE ALL ON app.roles, app.permissions, app.role_permissions, app.user_roles FROM app_runtime;

GRANT SELECT ON app.roles, app.permissions, app.role_permissions TO app_runtime;
GRANT SELECT, INSERT, DELETE ON app.user_roles TO app_runtime;
-- Deliberately no UPDATE privilege on user_roles.
