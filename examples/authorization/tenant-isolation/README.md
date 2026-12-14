# Tenant Isolation with PostgreSQL RLS

This example explores how to isolate data by tenant with Row-Level Security (RLS)
when multiple tenants use the same PostgreSQL database.

It focuses only on tenant boundaries. Per-user authorization within a tenant and data sharing
between tenants are outside its scope.

## Basic Approach

This example assumes the
[common basic approach for authorization patterns](../README.md#basic-approach).

- Set `app.tenant_id` within a transaction for each request to identify the target tenant.
- The current tenant can read, create, update, and delete its own data, but cannot access other
  tenants' data.
- In addition to hiding rows from `SELECT`, consider cross-tenant writes through `INSERT` and
  `UPDATE`, as well as ways constraint violations could reveal other tenants' data. This does not
  guarantee protection against every information-leakage path.

## Approaches Considered

| Approach | Advantages | Disadvantages | Decision |
|---|---|---|---|
| Separate DB per tenant | Makes isolation boundaries and backup units clear | Requires more management of connections, migrations, and cross-tenant operations | Out of scope |
| Separate schema per tenant | Separates objects within one DB | Requires per-schema permission and migration management. `search_path` alone does not provide isolation | Out of scope |
| Filter in the application | Simple to implement and flexible for each query | The DB cannot prevent omitted filters or access through alternate SQL paths | Do not use alone |
| Use RLS in the same DB | Enforces the boundary in the DB while retaining shared DB roles, connection pools, and table structures | Requires `tenant_id` to be set and cleared correctly | Adopted |

### Separate DB per Tenant

Separate connection targets make it easier to back up and restore each tenant independently and
make the isolation boundary explicit. However, managing connection targets, migrations, and shared
configuration grows with the number of tenants. Cross-tenant aggregation and data access also
require mechanisms that span multiple databases.

### Separate Schema per Tenant

Separate tables can be maintained for each tenant within one DB, making connection management
easier to share than with separate databases. However, permissions must be granted and migrations
must be managed per schema. `search_path` only resolves names; it does not guarantee isolation
without DB permissions.

### Filter in the Application

This approach adds a tenant condition to every query and can be implemented without major changes
to the existing data structure or DB configuration. However, the DB cannot prevent cross-tenant
access caused by an omitted condition or by alternate SQL paths such as `JOIN` operations and
administrative functions. Application-side filtering is used as an authorization measure alongside
RLS, but not as the sole defense for the tenant boundary.

This example adopts RLS because it can retain a shared schema and migrations while preventing
omitted conditions at the DB layer. Application-side filtering can be used as well, but existing
measures such as authentication and input validation are still required; RLS alone is not enough.

## Data Model and Keys

```mermaid
erDiagram
    tenants ||--o{ users : "contains"
    tenants ||--o{ documents : "contains"
    users ||--o{ documents : "creates"

    tenants {
        uuid id PK
        text name
    }

    users {
        uuid tenant_id PK, FK
        uuid id PK
        text username UK "UNIQUE with tenant_id"
    }

    documents {
        uuid tenant_id PK, FK
        uuid id PK
        uuid created_by FK "references users with tenant_id"
        text title
    }
```

| Table | Purpose |
|---|---|
| `tenants` | Manages the tenant list |
| `users` | Manages users belonging to tenants |
| `documents` | Manages data used to verify tenant isolation |

Both `users` and `documents` use `(tenant_id, id)` as their primary key. `id` is a UUID shared as an
internal key and a Web API identifier, with no separate public ID. Either UUID v4 or v7 can be stored
in a `uuid` column. If an external system's ID must be retained, consider a separate column. For a
comparison of key strategies and the rationale for this choice, see
[Key Design Considerations](#key-design-considerations) below.

## RLS Policies

RLS is enabled on `users` and `documents`, and a `RESTRICTIVE` policy requires the current tenant to
match each row's `tenant_id`.

```sql
CREATE POLICY documents_tenant_isolation ON app.documents
AS RESTRICTIVE FOR ALL TO app_runtime
USING (tenant_id = app.get_current_tenant_id())
WITH CHECK (tenant_id = app.get_current_tenant_id());
```

For PostgreSQL to allow a row, both of the following conditions must be met for policies that apply
to the executing role and operation:

```text
ANY PERMISSIVE policy is true
AND
ALL RESTRICTIVE policies are true
```

A `RESTRICTIVE` policy alone cannot allow a row, so this example also creates a `PERMISSIVE` policy
whose condition is `true` to allow all rows. The following policies are combined for the actual
decision:

| Table | Policy | Type | Target | Condition |
|---|---|---|---|---|
| `users` | `users_tenant_isolation` | `RESTRICTIVE` | All operations | `tenant_id` matches the current tenant |
| `users` | `users_tenant_access` | `PERMISSIVE` | `SELECT` | `true` |
| `documents` | `documents_tenant_isolation` | `RESTRICTIVE` | All operations | `tenant_id` matches the current tenant |
| `documents` | `documents_tenant_access` | `PERMISSIVE` | All operations | `true` |

The effective condition is therefore both the `PERMISSIVE` condition `true` and the `RESTRICTIVE`
condition `tenant_id = app.get_current_tenant_id()`. Even when a `PERMISSIVE` policy is `true`, the
`RESTRICTIVE` policy enforces the tenant boundary. If no tenant ID is set,
`app.get_current_tenant_id()` returns `NULL`, so no rows match.

### Adding Per-User Authorization Policies

`PERMISSIVE` policies are combined with `OR`. Therefore, adding a separate per-user condition as a
`PERMISSIVE` policy while retaining the broad `true` policy combines the two with `OR`, and the new
condition does not restrict anything.

When adding per-user authorization within the same tenant, replace `users_tenant_access` or
`documents_tenant_access` with an appropriate condition. Add conditions that must always apply to
every operation as `RESTRICTIVE` policies, and express conditions that permit access as `PERMISSIVE`
policies.

### `USING` and `WITH CHECK`

`USING` determines whether an existing row can be targeted by an operation, while `WITH CHECK`
determines whether written values are allowed.

| Operation | `USING` | `WITH CHECK` |
|---|---|---|
| `SELECT` | Evaluates the existing row to read | Not used |
| `INSERT` | Not used | Evaluates the newly inserted row |
| `UPDATE` | Evaluates the row before the update | Evaluates the row after the update |
| `DELETE` | Evaluates the existing row to delete | Not used |

Consequently, an `UPDATE` or `DELETE` targeting another tenant's row is excluded by `USING` and
affects zero rows. In contrast, inserting another tenant's row or changing `tenant_id` to another
tenant during an update violates `WITH CHECK` and produces an error.

If `WITH CHECK` is omitted from an `UPDATE` policy, that policy's `USING` condition is also used for
the updated row. This example specifies both to make read and write decisions explicit. Depending on
the operation, the required column-level `SELECT` privileges and a `SELECT` policy may also be
needed.

## DB Roles and Connection Context

| DB role | Purpose |
|---|---|
| `app_owner` | Owner of the schema and tables; cannot log in |
| `app_runtime` | Login role used by the application to connect |

For verification, an administrator switches to `app_runtime` with `SET ROLE app_runtime`. To use it
for a real connection, configure an authentication method such as a password separately.
`app_runtime` receives only `SELECT` on `users` and `SELECT`, `INSERT`, `UPDATE`, and `DELETE` on
`documents`; it receives no privileges on `tenants`. SQL privileges do not provide access to rows
that RLS denies, and RLS permissions do not allow an operation without the required SQL privileges.

Superusers and roles with `BYPASSRLS` bypass RLS. Table owners also normally bypass it. `app_owner` is
used only to manage schemas and tables, not by the application. To apply RLS to table owners as
well, specify `FORCE ROW LEVEL SECURITY`. This level of restriction is rarely needed. The
application uses `app_runtime`, which cannot bypass RLS.

At the start of a transaction, the application sets the authenticated tenant ID in a PostgreSQL
custom configuration parameter.

```sql
BEGIN;
SET LOCAL app.tenant_id = '00000000-0000-0000-0000-000000000001';
SELECT * FROM app.documents
WHERE tenant_id = app.get_current_tenant_id();
COMMIT;
```

Because `SET LOCAL` is reset at the end of the transaction, it prevents a value for one tenant from
remaining in a pooled connection for the next tenant. Do not use `SET` without `LOCAL`. If no value
is set, `app.get_current_tenant_id()` returns `NULL`, which does not satisfy the `RESTRICTIVE`
policy, so nothing can be read or modified. An empty tenant ID is also treated as `NULL`, and an
invalid UUID produces an error.

The DB does not authenticate this configuration value. Anyone who can execute arbitrary SQL with
`app_runtime` privileges can set a different tenant ID. The trust assumption is that the application
sets the correct tenant. Protection against SQL injection and stronger context validation must be
provided separately.

## Key Design Considerations

This section compares a globally unique `id` used as a single surrogate key against a composite key
using `(tenant_id, id)`. With the composite-key approach, `id` is still an application-generated
UUID, but its uniqueness is scoped to each tenant.

| Consideration | Single surrogate key | Composite `(tenant_id, id)` key |
|---|---|---|
| Identification | Identifies a row by `id` alone | Identifies a row by tenant context and `id` |
| References | Simplifies queries and foreign keys | Requires `tenant_id` on the referencing side |
| Uniqueness | Cannot be duplicated across any tenant | The same `id` can be used in different tenants |
| Indexes | Suited to searches by `id` alone | Suited to access narrowed by `tenant_id` |
| Key management | Easier to support with OR mappers and similar tools | Requires composite-primary-key support and careful API and cache key design |

If only a single surrogate key is used for primary and foreign keys, a DB foreign key cannot verify
that `documents.tenant_id` matches the referenced `users.tenant_id`. For example, a `Tenant A`
document could reference a `Tenant B` user. It would therefore be necessary to add the unique
constraint `UNIQUE (tenant_id, id)` and use both columns in the foreign key. When combined with an
`id` that is globally unique across tenants, this adds more indexes and diminishes the operational
benefit of using a composite key.

RLS does not hide unique or foreign-key constraints. With globally unique IDs or business-level
unique constraints, duplicate errors and similar responses may reveal that the same value exists
for another tenant. Composite keys can prevent duplicate errors caused by another tenant's values,
but do not eliminate information leakage through other paths, such as processing time or API error
responses.

This example uses `(tenant_id, id)` as the primary key for `users` and `documents` for the following
reasons:

- Referential integrity can be aligned with the `tenant_id` boundary.
- Allowing the same ID in different tenants reduces inference paths from global uniqueness
  constraints.
- The tenant condition used by RLS can match the structure of primary keys, foreign keys, and
  search conditions.

In exchange, the application and API cannot treat `id` alone as a global identifier. Rows must be
identified together with tenant context, and cache keys and messages must contain both. If a global
public ID is required, provide one separately from the composite key and design uniqueness and error
responses individually, accounting for possible leakage. Moving a tenant is a migration involving
related data and foreign keys rather than a normal update, regardless of the key strategy.

## Index Considerations

Enabling RLS does not automatically create indexes that support the tenant condition. This example
uses the B-tree indexes created by primary keys and unique constraints.

| Constraint providing the index | Main use |
|---|---|
| `PRIMARY KEY (id)` on `tenants` | Tenant lookup by `id` |
| `PRIMARY KEY (tenant_id, id)` on `users` | User lookup within a tenant and referential integrity checks for `documents.created_by` |
| `UNIQUE (tenant_id, username)` on `users` | Username lookup and uniqueness checks within a tenant |
| `PRIMARY KEY (tenant_id, id)` on `documents` | Filtering by tenant and document lookup within a tenant |

There is little performance difference from the column order of the composite index when both
`tenant_id` and `id` are specified. When designing indexes for RLS conditions together with `WHERE`
and `ORDER BY`, `tenant_id` is generally placed first. With `(tenant_id, id)`, the index can also be
used for tenant-scoped list queries that do not specify `id`. RLS automatically applies the
`tenant_id` condition, but the application also states it explicitly to make the search intent clear.

One additional candidate is `documents(tenant_id, created_by)`. Because the current primary key does
not include `created_by`, this index could support foreign-key reference checks when users are
deleted or updated, as well as document searches by creator.

```sql
CREATE INDEX ix_documents_tenant_created_by
    ON app.documents (tenant_id, created_by);
```

This example's minimal configuration does not create the additional index. In production, run
`EXPLAIN (ANALYZE, BUFFERS)` with representative data volumes and decide based on query performance,
write cost, and index size. Also use the actual plan to determine whether `tenant_id` needs to come
first.

## Verification Results

These are the results of running [04_tests.sql](./sql/04_tests.sql). All behaved as expected.

| # | Operation | Result |
|---|---|---|
| 1 | `SELECT` from `documents` with no tenant set | 0 rows |
| 2 | `SELECT` as `Tenant A` | Only 1 row, `Document A`, is visible |
| 3 | `UPDATE` a `Tenant B` row as `Tenant A` | 0 rows |
| 4 | `DELETE` a `Tenant B` row as `Tenant A` | 0 rows |
| 5 | `INSERT` a `Tenant B` row in a `Tenant A` context | RLS violation |
| 6 | Change a `Tenant A` row's `tenant_id` to `Tenant B` | RLS violation |
| 7 | Set a `Tenant B`-only user as the creator of a `Tenant A` row | Foreign-key violation |
| 8 | `INSERT` / `UPDATE` / `DELETE` a `Tenant A` row | All succeed; `UPDATE` and `DELETE` each affect 1 row |
| 9 | `SELECT` as `Tenant B` | Only 1 row, `Document B`, is visible |
| 10 | Set an invalid tenant ID | UUID conversion error |
| 11 | Check the setting after `ROLLBACK` | Returns to the unset state from before the transaction |
| 12 | Check the setting after `COMMIT` | Returns to the unset state from before the transaction |

The seed data uses the same user ID, username, and document ID in different tenants. Tests 2 and 9
also verify that rows with the same document ID are visible only from their respective tenants.

Run the tests with:

```sh
./run-tests.sh
```

Change the target host and user with `PGHOST` and `PGUSER`. The script drops the existing
`demo_authz_isolation` database and recreates it.

## Open Questions

- **Tenant context authenticity**: Because `app.tenant_id` is not authentication information, which
  layer should provide the authenticated tenant, and how can SQL prevent it from being changed
  arbitrarily?
- **Mapping users to tenants**: Should tenant membership be verified only by the application, or
  also by the DB using a value such as `app.user_id`? How should operation permissions within the
  same tenant be represented?
- **Boundaries for administrative and cross-tenant operations**: Which roles, paths, and auditing
  methods should be used for administrative operations with `app_owner` or a superuser, backups,
  cross-tenant aggregation, and inter-tenant sharing?
- **IDs and external integrations**: If integration with external systems requires a global public ID
  or external ID, which value should be used as the API, message, and cache key?
- **Constraint errors and information leakage**: Can other tenants' data be inferred from unique
  constraints, foreign keys, processing time, row counts, or similar signals? Should the API return
  the same response for a nonexistent resource and a resource without permission?
- **Indexes and performance**: Should additional indexes such as
  `documents(tenant_id, created_by)` be adopted based on `EXPLAIN (ANALYZE, BUFFERS)` for actual
  queries, data volumes, and sort orders?

These choices depend on requirements and the operating environment, so alternative configurations
must also be verified.
