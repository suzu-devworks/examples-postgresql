# Tenant-level RBAC with tenant isolation

This example explores using Row-Level Security (RLS) to separate data by tenant when
multiple tenants share a PostgreSQL database.

It adds role-based access control (RBAC) to the environment configured in the
[tenant isolation example](../tenant-isolation/README.md).

Application-specific roles and permissions are stored in PostgreSQL tables.
The goal is to control which CRUD operations a user can perform on each table
within the current tenant, based on the roles assigned to that user.
The shared database roles `app_owner` and `app_runtime` are used as PostgreSQL
roles; no PostgreSQL role is created for each user.

The prerequisite example supplies the tenant boundary. This README does not
redefine tenant isolation or cover cross-tenant access or cross-tenant sharing.

## Basic policy

The RBAC layer is expected to provide the following capabilities:

- Use the shared `app_runtime` connection role.
- Store application-specific roles and permissions in PostgreSQL tables.
- Assign multiple roles to one user and combine their permissions with `OR`.
- Define operation-level permissions such as `document.read` and `document.update`.
- Configure operation-specific RLS policies for each tenant-specific table.
- Grant no permissions when the tenant or user context is unset.

The prerequisite tenant isolation enforces the tenant boundary, while RBAC
limits the operations available within that boundary.

### Scope

This example covers:

- Authorization of `SELECT`, `INSERT`, `UPDATE`, and `DELETE` on the sample tables
- Assignment and removal of application roles
- Permission data managed separately from RLS policies
- Transaction-scoped `app.tenant_id` and `app.user_id` settings
- A `SECURITY DEFINER` permission-checking function called from RLS policies
- A design that grants additional permissions to the owner identified by
  `documents.created_by`

This example does not cover:

- Cross-tenant access, cross-tenant sharing, or tenant discovery
- User authentication, password management, or per-user PostgreSQL roles
- ReBAC or ABAC
- Deny permissions, role hierarchies, or temporary role grants
- A UI or API for managing users, roles, permissions, and assignments
- Column-level authorization

### Prerequisite tenant isolation

This example assumes the
[tenant isolation example](../tenant-isolation/README.md).
In this directory, `01_role.sql` and `02_tenant-isolation-schema.sql` are
symbolic links to the prerequisite roles and schema.
`04_seed.sql` contains both the prerequisite seed data and the additional RBAC
seed data. There is no need to copy and prepare it in a separate file.

The RBAC example assumes that the following components exist:

- The shared PostgreSQL roles `app_owner` and `app_runtime`
- The `app` schema
- The `tenants`, `users`, and `documents` tables
- The `app.get_current_tenant_id()` function
- Composite keys and foreign keys that include tenant IDs
- `RESTRICTIVE` tenant policies for tenant-specific tables
- The transaction-scoped `app.tenant_id` setting

The prerequisite example provides broad `PERMISSIVE` policies that allow all
applicable operations within a tenant so that tenant isolation can be tested by
itself. Remove or replace the following broad policies when configuring RBAC.

| Table | Broad policy created by the prerequisite example | RBAC handling |
|---|---|---|
| `users` | `users_tenant_access` for `SELECT` | Replace with `users_select` |
| `documents` | `documents_tenant_access`, which allows all operations | Replace with operation-specific policies |

Do not leave broad `PERMISSIVE` policies in place. PostgreSQL combines applicable
`PERMISSIVE` policies with `OR`, so an `USING (true)` or `WITH CHECK (true)` that
remains could bypass the RBAC restrictions.

Leave the `RESTRICTIVE` tenant policies unchanged. The RBAC design shown here does
not require any changes on the tenant-isolation side.

## Approaches considered

| Approach | Advantages | Disadvantages | Decision |
|---|---|---|---|
| Create a PostgreSQL role for each user | Directly uses `GRANT` and PostgreSQL role features | The number of roles and connection-management requirements grows with the user count; poor fit with connection pooling | Not adopted |
| Evaluate RBAC only in the application | Can be implemented flexibly around business requirements | Cannot protect against omitted checks or SQL executed through other paths, such as administrative jobs, at the database level | Not adopted alone |
| Write role names directly in RLS policies | Authorization can be decided by policies alone, keeping the configuration simple | Policies must be changed whenever a role's permissions change | Not adopted |
| Use role and permission tables in RLS decisions | Retains shared database roles while representing permission changes as data; can enforce operation-specific conditions in the database | More permission data, decision functions, and policies to manage | Adopted |

### Create a PostgreSQL role for each user

This approach manages users using only PostgreSQL roles and `GRANT`. It can use the
standard role features, but it requires creating more database roles as the user
count grows.

Web applications typically use a shared connection role and connection pool.
Switching to a database role for each user would complicate connection
management, so this example does not use that design.

### Evaluate RBAC only in the application

In this approach, the application retrieves the authenticated user's roles and
permissions and determines before execution whether an operation is allowed.
Although this makes it easy to implement decisions that match business
requirements, every SQL path executed by the application must include the same
checks.

The database cannot protect against an omitted check or SQL executed through
another path, such as an administrative job. Application-side checks can be used
in addition, but not as the sole RBAC defense.

### Write role names directly in RLS policies

This approach writes role names such as `admin` and `editor` directly into RLS
policies. It is simple when there are few roles and they do not change, but the
policies must be modified whenever the permissions included in a role change.

Adding another role that shares the same operation permissions also requires
adding its name to every relevant policy. Because this tightly couples role
configuration to RLS policy definitions, this example does not use the approach.

### Use role and permission tables in RLS decisions

This approach stores roles, permissions, their relationships, and user
assignments in tables. RLS policies check the stable permission name required
for an operation. Changes to the permissions included in a role can be
represented by changing `role_permissions` data, while policies refer only to
stable permission names such as `document.read`.

The `RESTRICTIVE` policies from the prerequisite example maintain tenant
isolation, and the `PERMISSIVE` RBAC policies determine which operations are
allowed within the same tenant.

Whether an operation is allowed is determined by satisfying all three of the
following conditions:

```text
Database privileges for the SQL command
AND tenant boundary enforced by RESTRICTIVE RLS policies
AND the PERMISSIVE RBAC policy for the target command
```

Database privileges and RLS policies serve different purposes:

- `GRANT` determines whether `app_runtime` can execute an SQL command on a table.
- Tenant policies determine which tenant's rows may be targeted.
- RBAC policies determine which operations the current user may perform within
  that tenant.

Having RBAC permission does not automatically grant the SQL command privilege.
Likewise, having an SQL privilege does not allow RLS to be bypassed.

## Data model and keys

The roles discussed here are application-specific data, not PostgreSQL roles.

```mermaid
erDiagram
    users ||--o{ user_roles : "is assigned"
    roles ||--o{ user_roles : "is granted"
    roles ||--o{ role_permissions : "contains"
    permissions ||--o{ role_permissions : "belongs to"

    roles {
        uuid id PK
        text name UK
    }

    permissions {
        uuid id PK
        text name UK
    }

    role_permissions {
        uuid role_id PK, FK
        uuid permission_id PK, FK
    }

    user_roles {
        uuid tenant_id PK, FK
        uuid user_id PK, FK
        uuid role_id PK, FK
    }
```

| Table | Scope | Purpose |
|---|---|---|
| `roles` | Shared | Define application roles |
| `permissions` | Shared | Define stable permission names |
| `role_permissions` | Shared | Associate roles with permissions |
| `user_roles` | Tenant-specific | Assign roles to users |

Multiple roles can be assigned to a single user. If any of the assigned roles
contains the requested permission, the user is considered to have it. Because no
deny permissions are provided, permissions are combined only additively.

### Permission names

Policies refer to stable permission names rather than role names. This allows the
contents of a role to be changed by modifying `role_permissions`, without
rewriting RLS policies.

Because this example uses only a few target tables, permission names combine a
domain name and a table operation, such as `document.read`. This is a simple
granularity intended to demonstrate RBAC. In a real application, design
permissions around business-domain boundaries, use cases, or user operations
rather than the database table structure.

For example, if the document domain has distinct responsibilities for
publishing, approving, sharing, and archiving, consider permission names such as
`document.publish` and `document.approve`. The same business-operation permission
names can be retained even when internal tables are normalized or split. For
operations that span multiple tables, permissions can be defined by use case
rather than by individual SQL command. On the other hand, overly granular
permissions make role assignment and policy management more complex, so align
them with the actual boundaries at which authorization decisions are required.

| Permission | Allowed operation |
|---|---|
| `document.read` | `SELECT` on `documents` |
| `document.create` | `INSERT` on `documents` |
| `document.update` | `UPDATE` on `documents` |
| `document.delete` | `DELETE` on `documents` |
| `user.read` | `SELECT` on `users` |
| `user.role.read` | Read all role assignments in the current tenant |
| `user.role.assign` | Add and remove roles assigned to other users |

The seed data defines the following application roles.

| Role | Permissions |
|---|---|
| `reader` | `document.read` |
| `editor` | `document.read`, `document.create`, `document.update` |
| `admin` | All permissions in the example |

Reading one's own role assignments does not require `user.role.read`.
`user.role.assign` can change only other users' assignments; it cannot change the
executing user's own assignment. Therefore, an `admin` can grant `admin` to
another user, but cannot change their own role assignment through this policy.

## RLS policies

### Table-level CRUD control

This example combines PostgreSQL database privileges with RLS policies to control
CRUD operations.

| Table | `SELECT` | `INSERT` | `UPDATE` | `DELETE` |
|---|---|---|---|---|
| `tenants` | No privilege for `app_runtime` | None | None | None |
| `users` | `user.read` | None | None | None |
| `documents` | `document.read` or owner | `document.create` or owner | `document.update` or owner | `document.delete` or owner |
| `roles` | SQL `SELECT` privilege | None | None | None |
| `permissions` | SQL `SELECT` privilege | None | None | None |
| `role_permissions` | SQL `SELECT` privilege | None | None | None |
| `user_roles` | Own assignment or `user.role.read` | `user.role.assign` and another user | None | `user.role.assign` and another user |

The policies corresponding to each operation are as follows:

| Policy | Behavior |
|---|---|
| `documents_select` | Checks `app.has_permission('document.read')` in `USING` |
| `documents_insert` | Checks `app.has_permission('document.create')` in `WITH CHECK` |
| `documents_update` | Checks `document.update` in both `USING` and `WITH CHECK` |
| `documents_delete` | Checks `document.delete` in `USING` |
| `documents_owner_access` | Allows all operations on rows whose `created_by` matches the current user |
| `users_select` | Checks `user.read` in `USING` |
| `user_roles_select` | Allows own assignments or `user.role.read` |
| `user_roles_insert` | Allows `user.role.assign` when the target is another user |
| `user_roles_delete` | Allows `user.role.assign` when the target is another user |

The CRUD policies for `documents` are defined as follows. Keep the prerequisite
`RESTRICTIVE` tenant policies and remove only `documents_tenant_access`, which
allows everything within the tenant, replacing it with `PERMISSIVE` RBAC
policies.

```sql
DROP POLICY documents_tenant_access ON app.documents;

CREATE POLICY documents_select
ON app.documents
AS PERMISSIVE
FOR SELECT
TO app_runtime
USING (app.has_permission('document.read'));

CREATE POLICY documents_insert
ON app.documents
AS PERMISSIVE
FOR INSERT
TO app_runtime
WITH CHECK (app.has_permission('document.create'));

CREATE POLICY documents_update
ON app.documents
AS PERMISSIVE
FOR UPDATE
TO app_runtime
USING (app.has_permission('document.update'))
WITH CHECK (app.has_permission('document.update'));

CREATE POLICY documents_delete
ON app.documents
AS PERMISSIVE
FOR DELETE
TO app_runtime
USING (app.has_permission('document.delete'));

CREATE POLICY documents_owner_access
ON app.documents
AS PERMISSIVE
FOR ALL
TO app_runtime
USING (created_by = app.get_current_user_id())
WITH CHECK (created_by = app.get_current_user_id());
```

`documents.created_by` identifies whether the current user owns a target row.
Owners are allowed CRUD on their own rows even without the operation-specific
RBAC permission. RBAC and owner checks are combined with `OR` as separate
`PERMISSIVE` policies. Authorization of existing rows, updated values, and
inserted values follows the `USING` and `WITH CHECK` behavior described in the
prerequisite example.

Role-assignment changes are represented only by `INSERT` and `DELETE`. Because
`app_runtime` is not granted `UPDATE` on `user_roles`, no separate policy is
needed to change the target user and role in a single statement.

### Permission checks

`app.has_permission(text)` follows these relationships to check whether the
requested permission exists:

```text
user_roles -> role_permissions -> permissions
```

`user_roles` is filtered using both `app.get_current_tenant_id()` and
`app.get_current_user_id()`. It uses `EXISTS` and returns `true` if any assigned
role contains the requested permission.

```sql
CREATE FUNCTION app.get_current_user_id()
RETURNS uuid
LANGUAGE sql
STABLE
AS $function$
    SELECT NULLIF(current_setting('app.user_id', true), '')::uuid;
$function$;

CREATE FUNCTION app.has_permission(p_permission_name text)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = pg_catalog, app
AS $function$
    SELECT EXISTS
    (
        SELECT 1
        FROM app.user_roles AS ur
        INNER JOIN app.role_permissions AS rp ON rp.role_id = ur.role_id
        INNER JOIN app.permissions AS p ON p.id = rp.permission_id
        WHERE ur.tenant_id = app.get_current_tenant_id()
          AND ur.user_id = app.get_current_user_id()
          AND p.name = p_permission_name
    );
$function$;
```

This function is called from the `SELECT` policy on `user_roles`. If the
function accessed the same table with `app_runtime` privileges, it could
recursively evaluate the same policy. For this reason, the SQL under
consideration defines `app.has_permission(text)` as `SECURITY DEFINER` and sets
its owner to `app_owner`.

This approach depends on the following conditions:

| Condition | Purpose |
|---|---|
| `app_owner` owns `user_roles` | Allows the `SECURITY DEFINER` function to read assignments with owner privileges and determine permissions without recursively evaluating the `user_roles` policy |
| RLS is enabled on `user_roles`, but `FORCE ROW LEVEL SECURITY` is not set | Applies RLS to ordinary `app_runtime` access while allowing the function executed as the owner to read all assignments |
| `app_runtime` is not the table owner and does not have `BYPASSRLS` | Prevents the application connection from bypassing RLS and directly reading `user_roles` without going through the function |
| Fix the function's `search_path` | Prevents name resolution during `SECURITY DEFINER` execution from depending on the caller's environment or using same-named objects in another schema |
| Schema-qualify object names inside the function | Explicitly identifies references in addition to the fixed `search_path`, reducing paths that could resolve to unintended functions or tables |
| Revoke `EXECUTE` on the function from `PUBLIC` | Prevents database roles without explicitly granted privileges from executing a function that can read assignments with owner privileges |
| Explicitly grant `EXECUTE` to `app_runtime` | Limits invocation to only the role needed to perform permission checks from RLS policies |

`SECURITY DEFINER` itself does not bypass RLS. In this example, the function
owner owns `user_roles`, and that table does not have `FORCE RLS`, so the function
can read assignments. If the owner or `FORCE RLS` configuration changes, the
permission-checking method must be reconsidered.

## Database roles and connection context

Use the same `app_owner` and `app_runtime` as in the prerequisite tenant-isolation
example. Do not create a PostgreSQL role for each user.

The tenant-isolation example sets `app.tenant_id` at the start of a transaction.
RBAC additionally sets `app.user_id` within the same transaction.

```sql
BEGIN;
SET LOCAL app.tenant_id = '00000000-0000-0000-0000-000000000001';
SET LOCAL app.user_id = '10000000-0000-0000-0000-000000000001';

-- Application statements run here.

COMMIT;
```

The permission-checking function uses both values. If the user ID is unset, or if
there is no role assignment for the tenant and user combination, the user is
treated as having no RBAC permissions.

`SET LOCAL` controls the lifetime of a value but does not guarantee its
authenticity. The application is responsible for correctly setting the
authenticated context values. The connection-pool and custom-setting trust
boundaries are explained in the prerequisite tenant-isolation example.

## Key design considerations

The key design for `tenants`, `users`, and `documents` is taken directly from the
[tenant-isolation example](../tenant-isolation/README.md#key-design-considerations).
The keys added for RBAC have the following structure:

- The primary key of `user_roles` is `(tenant_id, user_id, role_id)`.
- `(tenant_id, user_id)` references the composite primary key of `users`.
- `role_id` references the shared `roles` table.
- The primary key of `role_permissions` is `(role_id, permission_id)`.
- Role names and permission names are each unique within their shared master
  table.

Because `user_roles` contains a tenant ID, a foreign key can ensure that a user's
assignment references `users` in the same tenant. Role and permission definitions
are shared, while assignments to users are tenant-specific.

## Index considerations

The permission check is an existence test that uses these primary-key
relationships:

```text
user_roles (tenant_id, user_id, role_id)
role_permissions (role_id, permission_id)
permissions (name)
```

`EXISTS` expresses the intent of an existence test and can stop at the first
match, but it is not always faster than a `JOIN` or aggregation. Use real data to
check index usage, function-call counts, `InitPlan`, and the number of target rows
with `EXPLAIN (ANALYZE, BUFFERS)`.

Measure the effect of reverse-lookup indexes on read performance and their write
cost, and retain only the necessary indexes. `EXPLAIN ANALYZE` actually executes
the query, so run checks for data-modifying statements inside a transaction and
`ROLLBACK`.

## Data-owner access

This section covers a configuration in which data owners can perform CRUD
regardless of role permissions, but only on rows they own. In this design,
assigning or removing roles or granting the `document.delete` permission alone
cannot change an owner's ability to delete. Here, an "owner" is a user whose ID
matches `documents.created_by`. `created_by` is used as the owner to keep the
example simple; when the creator and owner are separate concepts, add a separate
field such as `owner_user_id`.

Owner permission is added to RBAC as follows:

```text
Tenant boundary
AND
(
  RBAC permission required for the operation
  OR
  Owner of the target row
)
```

The tenant boundary remains mandatory through a `RESTRICTIVE` policy. If owner
permission were made `RESTRICTIVE`, it would also restrict role permissions such
as `admin` from accessing rows owned by other users. The owner condition is
therefore also `PERMISSIVE`.

The current SQL configures the following owner policy in addition to the
operation-specific RBAC policies:

```sql
CREATE POLICY documents_owner_access
ON app.documents
AS PERMISSIVE
FOR ALL
TO app_runtime
USING (created_by = app.get_current_user_id())
WITH CHECK (created_by = app.get_current_user_id());
```

This policy permits `SELECT`, `INSERT`, `UPDATE`, and `DELETE` whenever the
current user is the owner. A user can perform these operations as the owner even
without the required role permission. Because the owner policy and
operation-specific RBAC policies are combined with `OR`, satisfying either
"is the owner" or "has the operation permission" is sufficient.

### Relationship to roles

Owner permission does not take precedence over role permissions; it adds another
condition under which access is allowed. This produces the following results:

| Condition | When the user has the permission | When the user is the owner |
|---|---|---|
| Read a row owned by the user | Allowed if the required RBAC permission exists | Allowed even without `document.read` |
| Create a row owned by the user | Allowed with `document.create`, and any creator within the same tenant can be specified | Allowed without `document.create` if the user is the owner after insertion |
| Update a row owned by the user | Allowed with `document.update` | Allowed even without `document.update` |
| Delete a row owned by the user | Allowed with `document.delete` | Allowed even without `document.delete` |
| Row owned by another user | Requires the operation-specific RBAC permission | Adds no permission because the user is not the owner |

Even after removing the `reader` role, a user retains CRUD access to rows they
own. Thus, when owners are unconditionally allowed CRUD, delete access is not
lost merely by adding or removing roles. A user's ability to delete is mainly lost
in one of the following cases:

- The owner is changed to another user and the current user lacks the required
  RBAC permission for deletion.
- `app.tenant_id` or `app.user_id` is unset or does not match the row.
- A `RESTRICTIVE` policy is added to determine suspension or a row lock, and its
  mandatory condition is not satisfied.
- The SQL `DELETE` privilege is revoked from `app_runtime`.
- The design is changed so the owner exception does not apply to the target
  table.

Distinguish these from failures caused by foreign keys or triggers. In those
cases, the data operation itself does not complete even when RLS permits it.

Similarly, there is no "deny" rule that gives suspension or permission revocation
precedence over owner access. If such suspension conditions are needed, provide a
separate `RESTRICTIVE` policy that is always false for suspended users, or reject
the connection during authentication.

### Considerations

| Area | Consideration |
|---|---|
| Applicability | With the current structure, an owner can be defined only by `documents.created_by`. Determine separately for each table whether to apply the same rule to `users`, `user_roles`, and shared master tables. |
| Creator and owner | `created_by` is named to represent the historical creator. If ownership transfer is required, separate the audit-oriented `created_by` field from a field for the current owner. |
| `INSERT` | The `WITH CHECK` condition `created_by = app.get_current_user_id()` is required. If the owner can be set arbitrarily, another user can be granted ownership at creation time. |
| `UPDATE` `USING` | If the current user owns the pre-update row, it is a candidate for the user to update. Without RBAC permission, rows owned by other users are not update targets. |
| `UPDATE` `WITH CHECK` | The user must remain the owner after the update. Unless ownership transfer is separately authorized, transfer by the owner is rejected. |
| Ownership changes | Decide whether to prohibit all ownership changes or allow them only with an administrative permission such as `admin`. Column-level restrictions on `UPDATE` of the owner column are also needed. |
| `DELETE` | Owners can delete their own rows without a role permission. If deletion is prohibited by business rules, or logical deletion or approval is required, establish separate constraints from the owner exception. |
| `user_roles` | Treating a `user_roles` row as owner-accessible could become privilege escalation by allowing the user to add their own role assignments. This example does not apply the owner exception. |
| Role revocation | Because owner access remains, deleting a role alone cannot stop access to the user's own rows. Suspension or stopping all operations requires a separate mandatory condition. |
| Tenant boundary | The owner policy does not replace the tenant policy; it must always be combined with the `RESTRICTIVE` tenant condition using `AND`. |
| SQL privileges | Even if RLS permits the owner, the operation is unavailable unless `app_runtime` has the SQL privilege for the target command. Retain the existing `SELECT`, `INSERT`, `UPDATE`, and `DELETE` privileges if unrestricted CRUD is intended. |
| `RETURNING` and `SELECT` | To read a row returned by `UPDATE` or `DELETE` using `RETURNING`, even the owner needs the corresponding `SELECT` policy. `documents_owner_access` includes that `SELECT`. |
| Context authenticity | If `app.user_id` can be changed arbitrarily, a user can impersonate any owner. Correctly setting authenticated context is a prerequisite for owner control. |
| Foreign keys and user deletion | Decide whether to preserve rows through foreign keys, reassignment, or logical deletion when the owner user is deleted. |
| Performance | If owner lookups by `created_by` are frequent, measure whether `documents(tenant_id, created_by)` is used. |

### Owner-access test cases

`05_tests.sql` verifies at least the following:

- Roles such as `reader` have only their conventional permissions on rows not
  owned by the user.
- Even a user without a role can read, create, update, and delete only rows they
  own.
- An owner can read, update, and delete their own rows without
  `document.read`, `document.create`, `document.update`, or `document.delete`.
- An owner can insert only a row that specifies them as `created_by`.
- An owner cannot update or delete another user's rows.
- Attempts to change the owner to another user after `UPDATE` are rejected for
  all roles except the one expected to be allowed.
- Even when the same user ID is used in another tenant, the owner decision alone
  does not cross the tenant boundary.
- An `admin` can operate on rows in the same tenant that they do not own through
  RBAC permissions.
- Users cannot add their own roles through `user_roles`, so owner access does not
  cause privilege escalation.

The owner policy is already applied to the current SQL. Whether to separate the
creator from the owner, and who may transfer ownership through which path,
remain undecided.

## Test data and expected permissions

The seed data uses the following four users within the same tenant.

| User | Role |
|---|---|
| Alice | `admin` |
| Bob | `reader` |
| Carol | `reader` + `editor` |
| Eve | None |

### Document operations

| Operation | Alice | Bob | Carol | Eve |
|---|---|---|---|---|
| `SELECT` | All rows in the same tenant | All rows in the same tenant | All rows in the same tenant | Only owned rows |
| `INSERT` | Allowed within the same tenant | Only rows owned by the user | Allowed within the same tenant | Only rows owned by the user |
| `UPDATE` | All rows in the same tenant | Only owned rows | All rows in the same tenant | Only owned rows |
| `DELETE` | All rows in the same tenant | Only owned rows | Only owned rows | Only owned rows |

These results apply only within the same tenant selected by `app.tenant_id`.
Cross-tenant behavior is tested by the prerequisite tenant-isolation example,
not this RBAC example.

### Role assignments

| Operation | Expected result |
|---|---|
| Alice assigns a role to Bob | Allowed |
| Alice removes Bob's role | Allowed |
| Alice grants `admin` to another user | Allowed |
| Alice adds or removes her own role | Denied |
| Bob adds or removes another user's role | Denied |
| Bob reads his own assignment | Allowed |
| Bob reads another user's assignment | Denied |
| Alice reads all assignments in the current tenant | Allowed |

### Context and command results

| State | Expected result |
|---|---|
| `app.user_id` is unset | The RBAC permission check is `false`, and the owner check does not match |
| No corresponding role assignment | The RBAC permission check is `false`, but owner permission applies to owned rows |
| Undefined permission name | The permission check is `false` |
| Invalid UUID in a context value | UUID conversion error |
| `INSERT` is not allowed | RLS `WITH CHECK` error |
| `UPDATE` or `DELETE` target is invisible in `USING` | Zero rows affected |
| After `COMMIT` or `ROLLBACK` | Restores the context from before the transaction |

The application must distinguish a successful zero-row result from an
authorization error. Depending on `RETURNING` or referenced columns, the
corresponding `SELECT` permission and policy may also be required. Do not assume
that all denied commands produce the same result; verify the SQL actually used by
the application.

Do not return detailed database error messages directly to external API clients.

## Test results

These are the results of running [`05_tests.sql`](./sql/05_tests.sql). All tests
performed as expected.

| # | Operation | Result |
|---|---|---|
| 1 | Read a document with both tenant ID and user ID unset, or with only the user ID set | RBAC permission is `false`, and `documents` returns zero rows |
| 2 | As Alice (`admin`), operate on users, role assignments, and Bob-owned documents, and also read documents from `Tenant B` | All operations within the same tenant succeed. An undefined permission is `false`, and the `Tenant B` document returns zero rows |
| 3 | As Bob (`reader`), operate on documents and his own role assignment | All `Tenant A` documents can be read. Creation, update, and deletion succeed only on owned rows; changes to others' rows affect zero rows or violate RLS |
| 4 | As Carol (`reader` + `editor`), operate on documents | Read, create, and update are possible across the same tenant. Delete succeeds only on the user's own rows that match the owner policy |
| 5 | As Eve, who has no role, operate on documents | All `app.has_permission()` checks are `false`. CRUD is possible only on documents with the user as `created_by` |
| 6 | As Alice, add and remove `editor` and `admin` for Bob and attempt to change her own role assignment | Adding and removing other users' roles succeed. Adding or removing her own role is denied or affects zero rows; `UPDATE` on `user_roles` is denied by SQL privileges |
| 7 | Run permission checks and read documents with an unset, invalid, or nonexistent UUID | Unset and nonexistent IDs produce `false` permissions and zero documents. An invalid UUID produces a conversion error |
| 8 | Check the `SET LOCAL` context after `ROLLBACK` | `app.tenant_id` and `app.user_id` are unset in the next transaction |
| 9 | Check the `SET LOCAL` context on the same connection after `COMMIT` | `app.tenant_id` and `app.user_id` are unset in the next transaction |

Run the tests with:

```sh
./run-tests.sh
```

The connection host and user can be changed with `PGHOST` and `PGUSER`.
The script drops and recreates the existing `demo_authz_rbac` database.

`01_role.sql` and `02_tenant-isolation-schema.sql` are symbolic links to the
tenant-isolation files.

## Open questions

- Whether to separate the owner currently represented by `documents.created_by`
  into `owner_user_id`
- For a role with `document.update`, which can currently also change `created_by`,
  whether to prohibit ownership transfer or separate it by column privileges or
  `document.owner.transfer`
- How to give suspension or a stop-all-operations condition precedence over owner
  access
- The supported PostgreSQL version range, in addition to the PostgreSQL 19.0
  version used for testing
- Index and permission-check performance against real data

These choices depend on requirements and the operating environment, so
alternative configurations must also be evaluated.
