# Authorization Design for Cross-Tenant Data Sharing

This document examines how to design PostgreSQL access control for a system in which multiple tenants create, read, and
update one another's data.

As the proposed approach, it uses **PostgreSQL row-level security (RLS)** to implement the basic ReBAC
(relationship-based access control) pattern of **permission inheritance from a parent object**.

This example assumes the database roles, `app` schema, `tenants` table, and function for retrieving the current tenant
defined in the
[tenant-isolation example](../tenant-isolation/README.md).
The ReBAC setup scripts first run the shared `02_tenant-isolation-schema.sql`, then add the
ReBAC-specific schema.

## Terminology

This document uses "role" in two different senses, distinguished as follows:

| Term | Meaning |
| --- | --- |
| Database role | A role used to connect to the database and created by PostgreSQL's `CREATE ROLE`, such as `app_owner` or `app_runtime` |
| Application role | A role representing the permissions that a tenant has for a space (`admin`, `editor`, or `viewer`) |

In this document, a unit for sharing data between tenants is called a **space**.
It is analogous to a channel or space in a communication tool such as Slack or Google Chat.

Terms such as "Contract," "Collaboration," and "Exchange" were considered as alternatives to "space," but each suggests
a particular use case. This document therefore uses the more general term "space."

## Background and Requirements

In a system such as a data integration platform, tenant A must be able to create, read, update, and delete data shared
with tenant B. The requirements are as follows:

| Tenant | Allowed operations |
| --- | --- |
| Tenant A (creator) | Create, read, update, and delete |
| Tenant B (integration partner) | Create, read, and update (not delete) |
| Tenant C (additional sharing recipient) | Read only |
| Tenant D (unrelated) | **No operations allowed.** It must not even be able to infer that the data exists. |

Only the tenant that created the data may delete it, and the permissions granted to each tenant can vary by data item.

## Limitations of RLS by Tenant ID

A common RLS design for multi-tenant systems stores a `tenant_id` on each row and filters rows with
`tenant_id = current tenant`.
This assumes that one row belongs to one tenant and is not shared with other tenants, so it cannot represent the current
requirement, in which multiple tenants access one data item with different permissions.

The underlying problem is that ownership (who created the item) and access permissions (who can do what) are represented
by the same `tenant_id`. Separating these two concepts is the starting point of this design.

## Approaches Considered

| Approach | Summary | Assessment |
| --- | --- | --- |
| Per-object ACL | Store the tenants and operations allowed for each data item in a separate access-control-list table | The number of ACL rows grows with the number of data items multiplied by sharing recipients. Adding or removing a recipient requires updating every affected item. **Rejected** |
| ACL in an array column | Store values such as `readers uuid[]` on each row | Update conflicts and difficult auditing. **Rejected** |
| **ReBAC through RLS permission inheritance from a parent object** | Assign data to a parent object (space), assign tenants application roles for the space, and inherit data permissions from the space | The number of permission records depends on spaces multiplied by members, and the implementation stays entirely within PostgreSQL. **Proposed approach** |
| ReBAC through an external authorization service | Delegate decisions to a Zanzibar-style authorization service such as OpenFGA or SpiceDB | Suitable for complex, large-scale relationships. **Not currently needed.** Retained as a future option in "Reference: ReBAC Through an External Authorization Service." |

## Design Rationale

### Deriving Permissions from Relationships (ReBAC)

In RBAC (role-based access control), roles are assigned to users and permissions are assigned to roles.
In standard RBAC, a role is not tied to particular data, so it cannot directly express a requirement such as "B may edit
in its relationship with company A, but may only read in its relationship with company E."

In ReBAC (relationship-based access control), permissions are derived from the **relationship between a subject and an
object**.
This design records the relationship between a tenant (subject) and a space (object) as follows:

```text
space_members
  space_id          tenant_id  role (application role)
  A-B integration space  A          admin
  A-B integration space  B          editor
  A-B integration space  C          viewer
  E-B integration space  E          admin
  E-B integration space  B          viewer
```

B can have different relationships with different objects: `editor` for the A-B integration space and `viewer` for the
E-B integration space.
D has no relationship with any space, so it can see nothing.

Looking only at the relationship between a tenant and a space, this could also be described as RBAC with role
assignments scoped to a resource (commonly called "scoped role assignment" in practice, as with Azure RBAC scopes). This
design is called ReBAC because it includes permission inheritance through relationships between objects under the
"permission inheritance from a parent object" pattern.

### Permission Inheritance from a Parent Object

Permissions are granted only to a space (the parent object). Each data item (child object) stores only the space to
which it belongs.
To determine whether C may read data item X, the system follows the parent-child relationship: X belongs to space S, C
is a viewer of S, and therefore C may read X.

This is a typical ReBAC pattern, analogous to Google Drive, where sharing a folder also makes the files inside it
available.

This approach has the following advantages:

- No additional permission configuration is needed when data is created; permission is determined as soon as the data is
  assigned to a space.
- Adding C as a space member makes all existing and future data in the space readable at once.
- Removing C as a member makes all data in the space inaccessible at once, preventing incomplete revocation.
- The amount of permission metadata does not grow with the number of data items, making it easier to preserve RLS
  performance.

Exceptions to inheritance are determined by attributes of the child object. In this example, read and update permissions
are inherited from the space, while deletion is determined only by the data item's `created_by_tenant` (owner) because
the requirement says that only the creator may delete it.

### Centralizing Authorization Decisions (PDP)

The location at which an authorization decision is made is called the PDP (Policy Decision Point).
This design centralizes the PDP in the single function `app.find_permitted_space_ids()`, and every RLS policy uses that
function for its decision.
When the decision logic must be changed or extended, only this function needs to be modified.

## Implementation in PostgreSQL

The following explains [`03_rebac-schema.sql`](./sql/03_rebac-schema.sql).

The SQL files are split in execution order as follows:

| File | Contents |
| --- | --- |
| [`01_role.sql`](./sql/01_role.sql) | Shared `app_owner` and `app_runtime` database roles |
| [`02_tenant-isolation-schema.sql`](./sql/02_tenant-isolation-schema.sql) | Shared schema, `tenants`, and connection-context functions |
| [`03_rebac-schema.sql`](./sql/03_rebac-schema.sql) | ReBAC tables, functions, triggers, RLS, and GRANTs |
| [`04_seed.sql`](./sql/04_seed.sql) | Initial tenants and role permissions |
| [`05_tests.sql`](./sql/05_tests.sql) | Behavior-verification scenarios by operation |

`01_role.sql` and `02_tenant-isolation-schema.sql` are symbolic links to definitions managed by the
[tenant-isolation example](../tenant-isolation/README.md).
This avoids duplicating the shared role definitions and uses the same content across authorization examples.

### Database Role Configuration

| Database role | Purpose | RLS |
| --- | --- | --- |
| `app_owner` | Owner of tables and functions. Used for migrations. Cannot log in. Executes `SECURITY DEFINER` functions. | **Not applied** because this role owns the tables |
| `app_runtime` | Database role used by the application to connect | **Always applied** |

`FORCE ROW LEVEL SECURITY` is not configured.
This is because the PDP function uses `SECURITY DEFINER` (it runs with the privileges of the function owner), allowing
the owner to read `space_members` without RLS.
Therefore, **the application must not connect as `app_owner` or as a superuser.**

### Data Model

| Table | Role |
| --- | --- |
| `tenants` | Tenants |
| `spaces` | Spaces (parent objects). `created_by` identifies the tenant that created the space. |
| `space_members` | Relationships (application roles) between spaces and tenants, and membership state (`status`: `invited` / `active` / `left`) |
| `role_permissions` | Mapping between application roles and permissions |
| `entries` | Business data (child objects). `space_id` identifies the containing space, and `created_by_tenant` identifies the tenant that created the entry. |

The initial values of `role_permissions` are as follows. Because the mapping is stored in a table, an adjustment such as
"do not allow `editor` to create" can be made by changing only the data.

| Permission | `admin` | `editor` | `viewer` |
| --- | --- | --- | --- |
| `read` | ✓ | ✓ | ✓ |
| `create` | ✓ | ✓ | |
| `update` | ✓ | ✓ | |
| `manage_members` | ✓ | | |
| `delete_orphaned` | ✓ (default) | | |
| `delete_any` | Optional | | |

Creators may delete their own data regardless of application role.
`delete_orphaned` and `delete_any` allow deletion of data created by other tenants. Grant one of them to `admin`
according to the business requirements.

`entries` has **no** `tenant_id` column. Access control uses `space_id`, while `created_by_tenant` is used for deletion
decisions and auditing.

### Passing the Current Tenant

When a transaction starts, the application sets the authenticated tenant ID in a PostgreSQL custom configuration
parameter:

```sql
BEGIN;
SET LOCAL app.tenant_id = '<tenant UUID>';
-- ... business SQL ...
COMMIT;
```

Because `SET LOCAL` reverts when the transaction ends, **it prevents a different tenant's value from remaining in a
connection pool**.
Do not use `SET` without `LOCAL`. If the value is unset, `app.get_current_tenant_id()` returns `NULL`, making every
policy false (no rows can be read or modified).

### PDP: `app.find_permitted_space_ids`

```SQL
CREATE FUNCTION app.find_permitted_space_ids (perm TEXT) RETURNS SETOF UUID
LANGUAGE sql STABLE SECURITY DEFINER ROWS 10
SET search_path = pg_temp, app AS $$
  SELECT sm.space_id
  FROM app.space_members AS sm
  INNER JOIN app.role_permissions AS rp ON rp.role = sm.role
  WHERE sm.tenant_id = app.get_current_tenant_id()
  AND sm.status = 'active'
  AND rp.permission = perm;
$$;
```

The function returns "the set of spaces for which the current tenant has the specified permission."
Even when parent-subsidiary or delegation relationships are added later, only the decision path inside this function
needs to be extended; the policies and application SQL can remain unchanged.

`SECURITY DEFINER` is required because RLS also applies to `space_members`; referencing it from inside a policy would
otherwise create a recursive decision.
The function always filters by `app.get_current_tenant_id()`, so it does not disclose other tenants' membership
information. `SET search_path` is the recommended setting for a `SECURITY DEFINER` function because it prevents attacks
that replace the search path.

### RLS Policies

The policies for `entries` are as follows:

```sql
CREATE POLICY entries_select ON app.entries FOR SELECT
  USING (space_id = ANY (ARRAY(SELECT app.find_permitted_space_ids ('read'))));

CREATE POLICY entries_insert ON app.entries FOR INSERT
  WITH CHECK (space_id = ANY (ARRAY(SELECT app.find_permitted_space_ids ('create')))
        AND created_by_tenant = app.get_current_tenant_id ());

CREATE POLICY entries_update ON app.entries FOR UPDATE
  USING (space_id = ANY (ARRAY(SELECT app.find_permitted_space_ids ('update'))))
  WITH CHECK (space_id = ANY (ARRAY(SELECT app.find_permitted_space_ids ('update'))));

CREATE POLICY entries_delete ON app.entries FOR delete
  USING (
    space_id = ANY (ARRAY(SELECT app.find_permitted_space_ids ('read')))
    AND (
      created_by_tenant = app.get_current_tenant_id ()
      OR space_id = ANY (ARRAY(SELECT app.find_permitted_space_ids ('delete_any')))
      OR (
        space_id = ANY (ARRAY(SELECT app.find_permitted_space_ids ('delete_orphaned')))
        AND NOT EXISTS (
          SELECT
            1
          FROM
            app.space_members AS m
          WHERE
            m.space_id = entries.space_id
            AND m.tenant_id = entries.created_by_tenant
            AND m.status = 'active'
        )
      )
    )
  );
```

An owner may always delete its data while it remains a member of the space. A non-creator with the `delete_any`
permission can delete all data, while one with `delete_orphaned` can delete only orphaned data (see "Handling Orphaned
Data and Administrators").

The reasoning behind the UPDATE policy's `WITH CHECK` is explained in "UPDATE Policy `WITH CHECK` and Column-Level
Privileges."

Policies are also configured for `space` and `space_members`.
Only tenants with the `manage_members` permission (`admin`) can add or modify members, so B cannot invite D.
Members are not physically deleted; their `status` is changed to `left` to preserve history.

> [!IMPORTANT]
> **Performance Differences Between Policy Expressions**
>
> With `space_id IN (SELECT app.find_permitted_space_ids ('read'))`,
> PostgreSQL matches rows using a hashed sub-plan and is more likely to use a sequential scan (SeqScan).
> With `space_id = ANY (ARRAY(SELECT app.find_permitted_space_ids ('read')))`,
> the function is evaluated once as an InitPlan, allowing PostgreSQL to use the `space_id` index.
>
> Measured results for retrieving 50 records ordered by update time from 200,000 records:
>
> | Expression | Execution plan | Execution time |
> | --- | --- | --- |
> | `IN (SELECT ...)` | SeqScan (scans 200,000 records) | Approximately 15 ms |
> | `= ANY (ARRAY(SELECT ...))` | Bitmap Index Scan | Approximately 0.35 ms |
>
> The difference grows with data volume, so always use the ARRAY form. `ROWS 10` gives the
> planner a low estimate for the number of returned rows, making it more likely to choose an index.

<!--  -->
> [!WARNING]
> **`INSERT ... RETURNING` and RLS**
>
> With `INSERT ... RETURNING`, the inserted row must also satisfy the SELECT policy.
> When a space is created, this check occurs before the AFTER INSERT trigger registers the creator as an `admin`.
> Therefore, if the policy checked only membership, RETURNING would fail. `spaces_select` consequently also allows
> `created_by = app.get_current_tenant_id ()`.

### UPDATE Policy `WITH CHECK` and Column-Level Privileges

For an UPDATE policy, `USING` determines which existing rows may be updated, while `WITH CHECK` determines which
resulting rows are allowed.
This configuration relies on the following three points to prevent tampering with the columns used for decisions
(`space_id` and `created_by_tenant`).

**(1) If `WITH CHECK` is omitted, the `USING` condition is reused.** In PostgreSQL, when an UPDATE policy omits
`WITH CHECK`, the `USING` expression is also used to evaluate the updated row. This design nevertheless specifies
`WITH CHECK` explicitly.

**(2) `WITH CHECK` cannot compare values before and after the update.** It evaluates only the updated row and cannot
determine whether a value was changed from its previous state.
Consequently, policies alone produce the following behavior:

| Operation | With policies only |
| --- | --- |
| B moves data into a space for which it has no update permission | RLS violation (blocked by `WITH CHECK`) |
| B moves data into another space for which it has update permission | **Succeeds** |
| B changes `created_by_tenant` to itself | **Succeeds** (the column is not part of the `WITH CHECK` condition) |

For this reason, **PostgreSQL column-level privileges (per-column GRANTs) prohibit updates to the decision columns
themselves**.

```sql
GRANT SELECT, INSERT, DELETE ON app.entries TO app_runtime;
GRANT UPDATE (title, payload) ON app.entries TO app_runtime;
-- Limit the columns that can be updated
```

An attempt to update `space_id` or `created_by_tenant` results in `permission denied`.
When business columns are added, they must also be included in this GRANT.
Only `name` may be updated on `spaces`; only `role`, `status`, and `updated_at` may be updated on `space_members`.

**(3) Do not add the INSERT `WITH CHECK` condition.** The INSERT policy's `WITH CHECK` contains
`created_by_tenant = current tenant`, but adding this to the UPDATE policy would prevent B from updating data created by
A because the resulting row would still be owned by A.
In this design, where the owner and updater may differ, the UPDATE `WITH CHECK` must be defined separately from INSERT.

In summary, RLS (`USING` and `WITH CHECK`) controls whether a row may be updated, while column-level privileges protect
the columns used to make that decision.

The trigger function `app.set_updated_by_tenant()` automatically sets the updater and update time
(`updated_by_tenant` and `updated_at`).
There is no issue because columns modified inside a trigger are not subject to column-level privileges.

### Handling Orphaned Data and Administrators

**Problem:** If the original requirement—"only the creator may delete"—is retained, no tenant can delete data after its
creator leaves the space. This design calls data whose responsible subject, such as its creator, has disappeared
**orphaned data**.
For example, if A, an admin, gives the `admin` application role to B and then leaves, neither B nor A can delete data
created by A. Reading and updating orphaned data remain governed by space permissions, so the remaining members can
still perform those operations. The problem affects deletion only.

**Reference: Two Google Drive Models:** My Drive uses an individual ownership model in which each file has an owner (an
individual), so ownership must be transferred before that owner leaves.
Shared Drives use a container ownership model in which the shared drive (organization) owns the file. The file remains
after its creator leaves, and membership roles determine whether it can be deleted.
This design uses a mixed model: permissions are managed as with a Shared Drive, but deletion is determined by the
creator as in My Drive. Orphaned data arises from this combination. Also note that, unlike a Shared Drive, a space can
span companies, so admins may belong to different companies.

**Options Considered:** The options were organized along two axes: who other than the creator can delete, and what they
can delete.

| | Orphaned data only | All data |
| --- | --- | --- |
| Space owner (one tenant) | The owner cleans up orphaned data | The owner may delete all data |
| `admin` (multiple allowed) | Admins clean up orphaned data | Admins may delete all data |

**Decisions:**

1. **`admin` is responsible for cleanup. Any number of admins is allowed.**
   There is no concept of a space owner. Allowing each business to choose the number and composition of `admin` members
   makes the design suitable for more use cases.
   The trigger below prevents a space from ending up with no admins.
2. **An `admin` can delete all data, not just orphaned data.**
   In `role_permissions`, give `admin` either `delete_orphaned` (orphaned data only; default) or `delete_any` (all
   data). Because the policy combines both conditions with OR, changing the selection requires only a data change.
   `delete_any` permits deletion of data created by another tenant (another company). If it is adopted, soft deletion
   (allowing restoration for a limited period), audit logs, and creator notifications are recommended.
3. **The choice is system-wide.** `role_permissions` has one configuration for the whole system. To vary it by space,
   store a default option on the space or maintain a permission mapping for each space (see "Open Questions").

**Detecting orphaned data:** Data is orphaned when its creator is not an active member of the space (`status =
'active'`). Because this is evaluated from the current membership state, returning to the space makes the creator
non-orphaned again, and only the creator can delete the data. There is no need to store and rewrite an owner column for
each data item.

**Administrator Transfer Procedure:**

1. The current administrator (`admin`) grants the `admin` application role to a successor tenant.
2. The current administrator downgrades its own role or leaves. No new table or function is required.
   This is distinct from delegation, in which the original grantor retains its permissions while granting permissions to
   another company.

**Preventing the Loss of All Admins:** The trigger function `app.ensure_space_has_admin()` rejects a change that leaves
zero active `admin` members after an admin is demoted, leaves, or is deleted.

```sql
CREATE FUNCTION app.ensure_space_has_admin () RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_temp, app AS $$
BEGIN
  PERFORM 1 FROM app.spaces WHERE id = OLD.space_id FOR UPDATE;
  IF NOT EXISTS(SELECT 1 FROM app.space_members
                WHERE space_id = OLD.space_id
                AND role = 'admin' AND status = 'active') THEN
    RAISE EXCEPTION 'Space % cannot have zero active admins', OLD.space_id
      USING ERRCODE = 'check_violation';
  END IF;
  RETURN NULL;
END $$;

CREATE TRIGGER space_members_ensure_admin
  AFTER UPDATE OR DELETE ON app.space_members
  FOR EACH ROW
  WHEN (old.role = 'admin' AND old.status = 'active')
  EXECUTE FUNCTION app.ensure_space_has_admin ();
```

If two admins concurrently demote each other, both transactions could observe that the other admin exists and commit,
leaving zero admins.
To prevent this, the space row is locked with `SELECT ... FOR UPDATE` before counting, serializing changes to the same
space.
This assumes PostgreSQL's default transaction isolation level, `READ COMMITTED`.
`REPEATABLE READ` and `SERIALIZABLE` do not provide the same guarantee because they may continue reading an old snapshot
after waiting for a lock.

**Remaining Issues:** An admin can demote or remove another admin (unless it is the last one). Approval from a tenant
receiving an administrator transfer is not required. Both issues are listed under "Open Questions."

### Verification Results

These are the results of running [`05_tests.sql`](./sql/05_tests.sql). All behaved as expected.

| # | Operation | Result |
| --- | --- | --- |
| 1 | A creates a space, adds B as `editor` and C as `viewer`, and creates data | Success |
| 2 | B reads, updates, and creates data | Success |
| 2 | B deletes A's data | 0 rows (not deleted) |
| 3 | B changes `created_by_tenant` | Permission denied |
| 3 | B changes `space_id` (moves the data to another space) | Permission denied |
| 4 | B adds D as a member | RLS violation |
| 5 | C reads | Success |
| 5 | C updates | 0 rows (not updated) |
| 5 | C creates | RLS violation |
| 6 | D reads data, spaces, and members | All return 0 rows |
| 7 | Read with no tenant configured | 0 rows |
| 8 | A reads | Can see B's update (`updated_by_tenant` = B) and data created by B |
| 8 | A deletes data created by B | 0 rows (not deleted) |
| 8 | A deletes its own data | 1 row deleted |
| 9 | C reads after A changes C's status to `left` | 0 rows |
| 10 | A, the only admin, leaves | Error (a change cannot leave zero admins) |
| 12 | A makes B an admin and leaves (administrator transfer) | Success |
| 13 | C (`editor`) deletes A's orphaned data | 0 rows (not deleted) |
| 13 | B (`admin`) deletes data created by C while C is still a member | 0 rows (not orphaned) |
| 13 | B (`admin`) deletes data created by A | 1 row deleted |

Run the tests with:

```sh
./run-tests.sh
```

The destination host and user can be changed with `PGHOST` and `PGUSER`.
The script drops the existing `demo_authz_rebac` database and recreates it.

`01_role.sql` and `02_tenant-isolation-schema.sql` are symbolic links to tenant-isolation files.
After verification, `05_tests.sql` deletes the test data from `entries`, `space_members`, and `spaces`,
leaving the initial data from `04_seed.sql`.

### Future Extensions

Each extension adds another decision path to the PDP function `app.find_permitted_space_ids()`.

**Controlling Data Classification Within a Space:** If only part of the data in a space should be visible to C, first
consider splitting the space.
If that would be unnatural for the business, add a data-classification attribute (for example, standard/confidential) to
`entries` and configure which classifications each member may read.
This adds an element of ABAC (attribute-based access control). Limit the number of classification types so that the
design does not regress to per-object ACLs.

**Tenant Hierarchies (for example, Subsidiaries):** If "B' is a subsidiary of B and has the same permissions as B,"
create a table for parent-child relationships between tenants and make `find_permitted_space_ids()` also traverse the
parent's memberships.

```sql
CREATE TABLE app.tenant_relations (child_tenant uuid, parent_tenant uuid);
```

**Permission Delegation:** If "B delegates edit permission to C for a limited period," create a delegation table and
include unexpired delegations in the results from `app.find_permitted_space_ids()`.

```sql
CREATE TABLE app.delegations (
  space_id uuid, from_tenant uuid, to_tenant uuid, role text, expires_at timestamptz
);
```

Example of an extended `find_permitted_space_ids()`:

```sql
  SELECT space_id FROM app.space_members WHERE tenant_id = :me      -- Direct membership
  UNION
  SELECT m.space_id FROM app.space_members m
    INNER JOIN tenant_relations r ON r.parent_tenant = m.tenant_id
    WHERE r.child_tenant = :me                                      -- Through a parent tenant
  UNION
  SELECT space_id FROM app.delegations
  WHERE to_tenant = :me AND expires_at > now();                     -- Delegation
  -- (In practice, each path also filters application roles to the requested permission.)
```

**Space Hierarchies:** Give a space a parent space and allow members of the parent space to read child spaces.
If the hierarchy becomes deep enough to require many recursive decisions, consider using the approach described in
"Reference: ReBAC Through an External Authorization Service."

### Operational and Implementation Considerations

**Side-Channel Inference of Existence:** Even if RLS hides rows, a user may infer their existence through
unique-constraint violations ("that value already exists"), the result of a foreign-key constraint, whether an API
distinguishes `403` from `404`, or record counts and aggregate values.
Use UUID primary keys, scope uniqueness constraints to each space, and make the API return the same response (`404`)
whether access is denied or the resource does not exist.

**Connecting Database Role:** The application must always connect with `app_runtime`.
If an administrative UI or batch process uses `app_owner`, design it on the assumption that RLS is not applied.

**Indexes:** `entries(space_id, ...)` is required. Add frequently used ordering columns, such as update time, as
trailing columns in a composite index.
`space_members(tenant_id, status)` is also required because it is queried by `find_permitted_space_ids()`.

**Audit Logs:** Because multiple tenants update the same data, prepare a table early that records both the
`updated_by_tenant` value and a change history (who changed what and when).

**Per-Column Update Control:** A requirement such as "B may update only some columns" cannot be represented by either
RLS or column-level privileges (which apply per database role). Validate it with a trigger or in the application.

**Absence of Admins:** This is prevented by a trigger (see "Handling Orphaned Data and Administrators"). If changing the
transaction isolation level from READ COMMITTED, reconsider the prevention mechanism.

## Terms and Sources

| Term | Meaning | Context |
| --- | --- | --- |
| Access control | A mechanism that determines and enforces who may perform which operations on which resources. The decision itself is called "authorization." | General term |
| ACL (Access Control List) | An access-control method that enumerates who may perform which operations for each object. | General term |
| RBAC (Role-Based Access Control) | An access-control method that assigns permissions to roles and roles to users rather than assigning permissions directly to users. Inheritance between roles is defined as "hierarchical RBAC." | Standardized as ANSI INCITS 359 based on the NIST model |
| Scoped role assignment | A method that restricts a role assignment to a particular resource scope, as with Azure RBAC scopes. | A business term, not a standards term |
| ABAC (Attribute-Based Access Control) | A method that makes decisions using combinations of subject, object, and environmental attributes. | Defined in NIST SP 800-162 |
| ReBAC (Relationship-Based Access Control) | A method that derives permissions from relationships between subjects and objects or between objects. It can include RBAC because roles can also be represented as relationships. | Academically formalized by Fong et al. (2011). Widely adopted in industry after Google's Zanzibar paper (2019) |
| Permission inheritance from a parent object | Inheriting a child object's permissions from its parent (container). | A typical ReBAC pattern |
| PDP (Policy Decision Point) | The function that evaluates an access request and permits or denies it according to policy. | A term used in XACML (an OASIS standard) and elsewhere |
| RLS (Row-Level Security) | A database feature that controls access at the row level. In PostgreSQL, it is called "row security policies." | PostgreSQL feature |
| Column-level privileges | Privileges granted per column (`GRANT UPDATE (column_name) ON table_name TO role_name`). | PostgreSQL feature |
| Materialize | Store a computed result in advance (with the same meaning as a materialized view). | General term |
| New enemy problem | A problem in which access is granted based on stale permission information immediately after a permission is revoked. | Term from the Zanzibar paper (2019), with no established translation |
| Space | A unit for grouping and managing data. Members of a space receive access permissions to data in that space. | Term used in this document |
| Creator | The tenant that created the data (`created_by_tenant`). Used for deletion decisions and auditing; does not change. | Term used in this document |
| Orphaned data | Data for which no responsible subject, such as its creator, remains. In this document, data whose creator is not an active member of its space. | General term |
| Transfer | Moving a permission to another party so that the original holder loses it. In this document, transfer of administrator privileges. | General term |
| Delegation | Granting part of a permission to another party while the original holder retains it. | General term |

## Reference: ReBAC Through an External Authorization Service

This is not currently considered necessary, but the key points are included as a future option.

**Zanzibar:** An authorization system used internally by Google. Its design was published in a 2019 paper. It is not
offered as a product or library and is not a standard.
It represents permissions as relation tuples—combinations of object, relation, and subject—such as
`document:123#viewer@user:alice`.

**Implementations:** OSS projects and products based on the Zanzibar paper include SpiceDB, OpenFGA, Ory Keto, and
Permify. Each runs as a separate authorization service (PDP) queried by an application through an API or SDK. Schema
languages and APIs differ between products, so they are not interoperable.

**Mapping to This Design:** `tenant`, `space`, and `entry` correspond to object types in ReBAC; `admin`, `editor`, and
`viewer` correspond to relations; and permission inheritance from a space to data corresponds to "permission inheritance
from a parent object." This design can therefore be viewed as implementing the basic ReBAC pattern within PostgreSQL.

**Architecture When Adopted:** Move only the decision of "which tenant has which permission for which space" to the
authorization service, leaving the data itself and row filtering in PostgreSQL.
The authorization service should operate at the space level and should not store relationships for individual data
items. The implementation of the PDP function `find_permitted_space_ids()` can be replaced with a lookup against the
authorization service while leaving RLS policies and application SQL unchanged.

**Performance and Availability:** Querying a list from the authorization service for every request adds tens to hundreds
of milliseconds of latency from network round trips and enumeration. An authorization-service outage can also stop the
entire system.
When adopting such a service, materialize its decisions in a PostgreSQL table and have RLS reference that table. Changes
that revoke permissions alone should be reflected immediately to mitigate the new enemy problem.

**When to Consider Adoption:** Consider it when tenant hierarchies, permission delegation, and space hierarchies overlap
and recursive decisions or UNIONs in `find_permitted_space_ids()` become difficult to maintain.

## Open Questions

| Item | Details |
| --- | --- |
| Deletion after leaving a space | Should an owner still be able to delete its data after leaving the space? (Currently no; an `admin` cleans it up as orphaned data.) |
| Data created by a departing tenant | Should data created by a tenant that leaves remain in or be taken over by the space? |
| Approval for adding members | Is it sufficient for an `admin` to add a member alone, or should existing members approve? (`status = 'invited'` could be used.) |
| Scope for selecting deletion permissions | Should `delete_orphaned` or `delete_any` be selected system-wide or per space? |
| Demotion between admins | Should one admin be allowed to demote or remove another admin as it currently can? |
| Consent to administrator transfer | Should the tenant becoming the new administrator be required to consent? |
| Viewing a space after its creator leaves | Because the `space_select` condition allows the creator to read the space, the row (including its name) remains visible after the creator leaves, although its data is not. To make the space completely invisible, create spaces through a function and remove this condition. |
| Space granularity | What constitutes one space (a group of business partners, a project, or a contract)? |
| Need for data classification | Is data-classification control needed within a space? |
| Physical or logical deletion | Should `entries` be soft-deleted for audit requirements? |
| Change history | Design of the audit-log table |
