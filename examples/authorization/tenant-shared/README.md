# Cross-Tenant Sharing with Tenant Isolation

This example explores how to share selected data with another tenant while isolating
tenant data through Row-Level Security (RLS) in a PostgreSQL database used by
multiple tenants.

The example includes SQL for validating sharing boundaries and the results of
those checks. This document treats exceptions to tenant boundaries caused by
sharing separately from RBAC within a tenant.

The approach in which permissions are inherited from a parent object is covered
in the separate [ReBAC example](../rebac/README.md).

## Basic Approach

This example builds on the [tenant isolation example](../tenant-isolation/README.md).
It permits limited exceptions to tenant boundaries through explicit sharing
relationships that identify the destination tenant.

Cross-tenant sharing follows these rules:

- Manage sharing per data item, not per tenant
- Explicitly specify the operations permitted to the destination tenant
- Allow only the owning tenant to create, modify, or revoke sharing settings
- Use RLS to prevent unshared tenants from viewing or modifying data
- Evaluate tenant-local RBAC and sharing permissions separately
- Manage business workflows such as sharing creation, approval, and notification
  in the application

Sharing is an exception to the normal tenant boundary. Therefore, enforcing the
scope of sharing relationships in the database is valuable for preventing
information leaks when a sharing check is omitted.

Implementing overly detailed sharing rules in RLS, however, duplicates
application responsibilities. The database should enforce only the sharing
boundary: a relatively infrequently changed boundary with a high impact if
compromised.

### Scope

This example covers:

- Direct sharing relationships between data and destination tenants
- Read and update permissions per destination
- `document_attachments` inheriting sharing from its parent document
- `document_comments` not being shared even when the parent document is shared
- Isolating the update scope for the destination tenant in
  `document_editable_content`
- Combining `RESTRICTIVE` tenant-isolation policies with sharing policies
- Access changes when sharing settings are created or removed
- RLS `USING` and `WITH CHECK` for shared data
- Indexes and execution plans for RLS policies that use sharing relationships

This example does not cover:

- ReBAC that inherits permissions from a parent object
- Resharing or multi-stage sharing
- Expiration, approval workflows, notifications, or audit history
- Column-level update control
- Tenant search or user invitations
- PostgreSQL roles per user
- Authentication, password management, or a UI or API for managing sharing
  settings

### Initial Implementation Scope

Rather than implementing complex sharing features all at once, use the following
sequence:

1. Direct sharing that represents the owning tenant and destination tenant
2. Sharing that grants read permission only
3. Access checks for the owning tenant, the destination tenant, and an unshared
   tenant
4. Verification that only attachments inherit the parent document's sharing
   scope
5. Verification that access is lost after sharing is revoked
6. Addition of update sharing only to `document_editable_content`

The destination tenant cannot freely update columns in `documents`. Values that
another tenant may modify are separated into `document_editable_content`, while
only the owning tenant can modify administrative information such as
`documents.title`, sharing settings, and ownership. This represents the update
scope through table-level RLS and SQL privileges without adding column-level
update controls.

### Tenant Isolation Prerequisites

This example assumes the following configuration defined in the
[tenant isolation example](../tenant-isolation/README.md):

- The shared `app_owner` and `app_runtime` PostgreSQL roles
- The `app` schema
- The `tenants`, `users`, and `documents` tables
- The `app.get_current_tenant_id()` function
- Composite keys and foreign keys that include the tenant ID
- Transaction-level `app.tenant_id` settings

For tables that can be shared, the strict tenant-isolation policies from the
prerequisite example are replaced with shared boundaries. Database roles and
connection context remain unchanged.

## Authorization Responsibilities

Whether a destination-tenant user may perform an operation is determined by
both sharing and tenant-local permissions.

```text
Database privileges for the SQL command
AND the owning tenant or a valid sharing relationship
AND an operation permitted to the destination tenant
AND user permission to perform the operation within the tenant
```

Sharing permissions do not replace tenant-local RBAC. For example, sharing a
document for reading does not grant access to users in the destination tenant
who are not allowed to read documents.

| Decision | Primary decision point | Reason |
|---|---|---|
| Whether the data is shared | Database | This is an invariant that prevents access from unshared tenants |
| Operations permitted to the destination | Database | This is the upper limit on cross-tenant operations such as reads and updates |
| User permissions within the tenant | Primarily the application; the database if necessary | The choice depends on tenant-local RBAC's change frequency and threat model |
| Approval, notification, and state transitions | Application | These are closely tied to business rules and tend to change frequently |

The database's sharing checks cannot express all business authorization rules.
The application must also determine who may manage sharing settings and which
operations destination-tenant users may perform.

## Considered Approaches

| Approach | Advantages | Disadvantages | Decision |
|---|---|---|---|
| Determine sharing only in the application | Easy to adapt to business rules; minimal impact on the existing architecture | The database cannot prevent omitted conditions or SQL executed through another path | Do not use alone |
| Write destination tenants directly into RLS policies | Simple when the conditions are fixed | Every change to a destination or shared item requires a policy change | Do not use |
| Use a sharing table in RLS checks | Sharing settings can be managed as data changes, and the database can enforce the boundary | More sharing tables, policies, and indexes to manage | Use for the sharing boundary |

### Determine Sharing Only in the Application

In this approach, the application retrieves sharing relationships and adds
sharing conditions to queries. It is easy to implement for a single access path,
but the database cannot prevent an omitted condition or SQL executed through
another path.

Application-side checks are still used, but they are not the sole defense for
the sharing boundary. If all access is restricted to one path and database users
are sufficiently controlled, this approach may be compared against its
maintenance cost.

### Write Destination Tenants Directly into RLS Policies

In this approach, destination tenant IDs are written directly into RLS policies.
It is simple in a test environment with fixed destinations, but every sharing
change requires DDL.

This is incompatible with a design that manages shared items and destinations as
data, so it is not used in this example.

### Use a Sharing Table in RLS Checks

In this approach, the sharing table stores the shared item, destination tenant,
permitted operations, and active state. RLS policies determine whether a
corresponding sharing relationship exists.

Sharing settings can be changed through SQL data operations, while RLS enforces
the sharing boundary. Protection of the sharing table itself, policy design,
performance, and behavior after revocation must also be validated.

## Data Model and Keys

The following table structure is the baseline design. Final table names and key
structures will be aligned with the prerequisite tenant-isolation example during
implementation.

```mermaid
erDiagram
    tenants ||--o{ documents : "owns"
    documents ||--o{ document_shares : "has"
    tenants ||--o{ document_shares : "receives"
    documents ||--o{ document_attachments : "contains"
    documents ||--o{ document_comments : "contains"
    documents ||--|| document_editable_content : "contains"

    tenants {
        uuid id PK
        text name
    }

    documents {
        uuid tenant_id PK, FK
        uuid id PK
        text title
    }

    document_shares {
        uuid document_tenant_id PK, FK
        uuid document_id PK, FK
        uuid shared_to_tenant_id PK, FK
        boolean can_read
        boolean can_update
    }

    document_attachments {
        uuid tenant_id PK, FK
        uuid id PK
        uuid document_id FK
        text filename
    }

    document_comments {
        uuid tenant_id PK, FK
        uuid id PK
        uuid document_id FK
        text body
    }

    document_editable_content {
        uuid tenant_id PK, FK
        uuid document_id PK, FK
        text content
    }
```

| Table | Role |
|---|---|
| `tenants` | Manages tenants |
| `documents` | Stores data managed by the owning tenant |
| `document_shares` | Manages direct sharing between a document and a destination tenant |
| `document_attachments` | Manages attachments that inherit the parent document's sharing scope |
| `document_comments` | Manages comments that remain unshared even when the parent document is shared |
| `document_editable_content` | Manages document content that may be updated by the destination tenant |

`document_shares` makes each target-document and destination-tenant pair unique.
It stores `can_read` and `can_update` for each destination tenant, and only the
owning tenant may modify sharing settings.

These are not permission names mapped directly to individual tables or
operations. They represent abstract read and update permissions that a
destination tenant has over the document's sharing scope. Each table's RLS
policies determine how these flags map to SQL operations.

| Sharing flag | RLS behavior |
|---|---|
| `can_read` | Permits `SELECT` on `documents`, `document_attachments`, and `document_editable_content` |
| `can_update` | Permits `UPDATE` on `document_editable_content` |

Therefore, `can_update` does not mean that all of `documents` may be updated.
Even with `can_update`, destinations cannot update `documents`,
`document_shares`, `document_attachments`, or `document_comments`.

Sharing can be activated or removed in the following ways:

- Physically delete the sharing row
- Use a state column such as `is_active`
- Use start and end timestamps to represent the validity period

This example represents revocation by physically deleting the row from
`document_shares`.

## RLS Policy Design

The baseline tenant-isolation principles remain in place. For tables that can be
shared, however, the boundary includes sharing relationships. The general access
decision is:

```text
The row's owning tenant = the current tenant
OR
A valid sharing relationship to the current tenant exists
```

The prerequisite example's `RESTRICTIVE` policy requiring the row's tenant ID
to match the current tenant cannot remain unchanged. Every `RESTRICTIVE` policy
must be satisfied, so adding another `PERMISSIVE` policy cannot permit sharing.

On shareable tables, the existing tenant policy must be replaced with "owning
tenant or a valid sharing relationship." The operation-specific boundaries,
including `USING` and `WITH CHECK`, are considered as follows:

| Operation | Condition required for the destination |
|---|---|
| `SELECT` | A sharing relationship that permits reads exists |
| `UPDATE` | An update-sharing relationship exists, and only the dedicated updatable table is modified |
| `DELETE` | Permitted only to the owning tenant |
| `INSERT` | Permitted only to the owning tenant |

This replacement makes an exception to the tenant boundary only for rows that
are shared. Tables that are not shared retain the strict tenant-isolation
policies from the prerequisite example.

A `RESTRICTIVE` policy alone cannot permit a row, so a `PERMISSIVE` policy that
enables the operation is also required separately from the sharing boundary.

If the database handles only the sharing boundary and the application evaluates
authorization within a tenant, the broad `PERMISSIVE` policy from the
prerequisite example can be retained. If tenant-local RBAC is also enforced in
the database, that policy is replaced with operation-specific RBAC policies. In
either case, the `RESTRICTIVE` sharing-boundary policy is retained alongside
them.

Actual operation authorization combines the following conditions:

| Condition | Role |
|---|---|
| SQL privileges such as `SELECT` and `UPDATE` | Restrict the SQL command itself |
| Owning tenant or sharing relationship | Restrict the rows that may be operated on |
| Operation permissions in the sharing relationship | Restrict the maximum operations permitted to the destination |
| Tenant-local user permissions | Restrict whether a destination-tenant user may perform the operation |

When adding `UPDATE`, both `USING` and `WITH CHECK` verify that sharing remains
valid before and after the update on the dedicated updatable table. Tests also
ensure that destinations cannot change the owning tenant or sharing settings.

## Policy Functions

Rather than duplicating `EXISTS` checks in every RLS policy, sharing checks are
consolidated in dedicated functions:

```text
app.can_read_shared_document(document_tenant_id, document_id)
app.can_update_shared_document(document_tenant_id, document_id)
```

Each function checks whether a valid sharing row exists for the current
`app.tenant_id`.

| Function | Condition checked |
|---|---|
| `can_read_shared_document` | The target document and destination tenant match, the share is active, and `can_read` is `true` |
| `can_update_shared_document` | The above conditions apply and `can_update` is `true` |

Policy functions are responsible only for checking the existence of a sharing
relationship and its flags. RLS policies explicitly determine the operations and
tables in which each function is used.

| Table | `SELECT` | `UPDATE` |
|---|---|---|
| `documents` | `can_read_shared_document` | Owning tenant only |
| `document_attachments` | `can_read_shared_document` | Owning tenant only |
| `document_editable_content` | `can_read_shared_document` | `can_update_shared_document` |
| `document_comments` | Not shared | Owning tenant only |

This design consolidates the semantics of the sharing-management table in one
place and makes it clear in each table's RLS policies whether read sharing or
update sharing is used. If the scope covered by RLS policies does not need to
change, changes to sharing conditions can be limited to the function.

### When Using `SECURITY DEFINER`

If `app_runtime` should not directly access `document_shares`, define the
sharing-check functions as `SECURITY DEFINER`. This is convenient, but the
functions execute with the owner's privileges rather than the caller's.
Therefore, validate the following during implementation:

- Grant the function owner only required privileges, and do not use it for
  application connections
- Fix `search_path` and schema-qualify object names whenever possible
- Revoke `EXECUTE` from `PUBLIC` and grant it only to required database roles
- Check only the owning tenant ID and document ID passed as arguments; do not
  permit the caller to reference arbitrary tables
- Obtain the current tenant ID from session context rather than trusting
  external input alone
- In `can_update_shared_document`, check both `can_read` and `can_update`
- Limit data retrieved by sharing-check functions to the minimum needed to
  confirm a sharing relationship

A `SECURITY DEFINER` function does not itself bypass RLS. It follows the RLS
application conditions for its owner, so the combination of the sharing table's
owner, RLS, and `FORCE ROW LEVEL SECURITY` must be considered explicitly.

A function that allows the destination tenant to be specified only through an
argument could also let the caller check another tenant's permissions. In this
example, the destination is not an argument; the function obtains it internally
from `app.get_current_tenant_id()`.

Because policy functions may be called for every SQL row, verify indexes that
match the query conditions, such as
`(document_tenant_id, document_id, shared_to_tenant_id)` on `document_shares`,
and inspect the actual execution plan.

## Read Sharing and Update Sharing

The sharing-management table contains `can_read` and `can_update`, while RLS
determines table-specific authorization.

| Sharing flag | What RLS permits | Destination operation |
|---|---|---|
| `can_read` | `documents`, `document_attachments`, and `document_editable_content` | `SELECT` |
| `can_update` | `document_editable_content` | `UPDATE` |

Update sharing includes read sharing. A destination with `can_update` can
therefore read the target document and updatable content, and can change values
only in the dedicated table.

An example sharing configuration is:

| Destination tenant | `can_read` | `can_update` | Result |
|---|---|---|---|
| B | `true` | `true` | Can read the document and related data, and update `document_editable_content` |
| C | `true` | `false` | Can read the document and related data, but cannot update it |
| D | `false` | `false` | Not shared |

As a normal consistency condition, `can_update = true` requires
`can_read = true`. A database `CHECK` constraint prohibits granting update
permission alone because that combination could incorrectly suggest that a row
can be updated without being read. The update policy for
`document_editable_content` checks both `can_read` and `can_update`.

`documents` itself contains administrative attributes such as the title and
owning tenant. The owner can manage every table, but destinations cannot update
`documents`. The same `can_update` permission must not allow changes to
attachments, comments, or sharing settings.

Values that another tenant may update are placed in a separate table for these
reasons:

- Avoid granting `UPDATE` on all of `documents`
- Define RLS per operation and table
- Exclude the owning tenant, parent data ID, and shared-item ID from the update
  scope
- Prevent newly added columns from automatically entering the updatable scope
- Make the writable table easier to inspect than a list of writable columns

As more updatable data is added, values with the same purpose and permission
boundary are grouped in a dedicated table. Values requiring different permission
boundaries are placed in separate tables. Column-level update checks can also be
implemented with RLS or triggers, but this example prioritizes table separation.

## Scope Sharing Linked to Parent Data

One representative table can be the parent sharing target, and its sharing
scope can extend to child tables that reference its ID. For example, with
`documents` shared through `document_shares` as the parent, manage these child
tables:

| Table | Treatment in the sharing scope |
|---|---|
| `document_attachments` | Inherit the parent's sharing scope |
| `document_comments` | Do not inherit the parent's sharing scope |
| `document_editable_content` | Inherit read sharing; update its content under update sharing |

Each child table follows the parent ID and uses RLS to determine whether a valid
sharing relationship exists for the current tenant. Sharing the parent does not
cause a child to be shared unless that sharing check is explicitly included in
the child's RLS policy.

```text
Child data
→ Parent data ID
→ Parent data's document_shares
→ Destination tenant
→ Current tenant
```

Sharing is therefore managed through `documents` and `document_shares`, while
each child table's RLS policy selects whether it belongs in the sharing scope.

Each table explicitly uses one of the following sharing scopes:

- Permit only the owning tenant
- Inherit the parent data's sharing settings for reads
- Permit only when both the parent data's sharing settings and additional RBAC
  permissions are satisfied
- Require a direct sharing setting separate from the parent data

New child tables default to allowing only the owning tenant. Only tables
intentionally intended to inherit the parent's sharing add that check to RLS,
preventing accidental sharing of sensitive data in new tables.

When using a sharing check in a child table, enable RLS before granting
privileges to `app_runtime`, and validate not only the candidate sharing scope
but also `WITH CHECK` for writes and tenant-local permissions. Complex checks can
be consolidated into a common function that checks sharing relationships, but
each table's policy explicitly chooses whether to use it.

Sharing inherited by following parent-child relationships resembles ReBAC
because permission is inherited from a parent object. This example handles only
simple scope inheritance from direct sharing of `documents`; complex hierarchies
and multi-level inheritance are separated into the
[ReBAC example](../rebac/README.md).

## Test Data and Expected Permissions

Prepare four tenants:

- A: The data-owning tenant
- B: A tenant allowed by A to read or update the data
- C: A tenant allowed by A only to read the data
- D: A tenant not granted sharing access

Tenant A owns document X, which has a comment and an attachment. In this
example, document X, `document_attachments`, and
`document_editable_content` are included in the sharing scope, while
`document_comments` can be read only by the owning tenant.

Configure sharing as follows:

| Destination | `can_read` | `can_update` |
|---|---|---|
| B | `true` | `true` |
| C | `true` | `false` |
| D | `false` | `false` |

The expected results are:

| Operation | A | B | C | D |
|---|---|---|---|---|
| `SELECT` on `documents` | Allowed | Allowed | Allowed | Denied |
| `UPDATE` on `documents` | Allowed | Denied | Denied | Denied |
| `UPDATE` on `document_editable_content` | Allowed | Allowed | Denied | Denied |
| `DELETE` | Allowed | Denied | Denied | Denied |

The expected parent and child access under read sharing is:

| Target | A | B | C | D |
|---|---|---|---|---|
| `documents` | Allowed | Allowed | Allowed | Denied |
| `document_attachments` | Allowed | Allowed | Allowed | Denied |
| `document_comments` | Allowed | Denied | Denied | Denied |
| `document_editable_content` | Allowed | Allowed | Allowed | Denied |

The initial implementation validates `can_read`, then enables only B's
`can_update`. RLS maps `can_read` to operations on target tables, so sharing
settings do not need to be separated by table.

### Test Cases

At minimum, verify the following:

- The owning tenant can operate on its own documents
- B and C can read only explicitly shared documents
- D cannot read an unshared document
- Even the same destination cannot read a document outside the sharing scope
- B and C lose read access after sharing is revoked
- A destination cannot change the document's `tenant_id`
- A destination cannot create, modify, or delete sharing settings
- B and C can read `document_attachments` through the parent document's sharing
- B and C cannot read `document_comments` even when the parent document is
  shared
- B can update `document_editable_content` through update sharing
- B cannot update `documents` or `document_attachments` even with update sharing
- C cannot update `document_editable_content` with read sharing alone
- A child table without a sharing check cannot be read even if its parent
  document is shared
- An operation is denied if either the sharing relationship or tenant-local
  user permission is absent
- If update sharing is added, C and D still cannot update

## Verification Results

These are the results of running [`05_tests.sql`](./sql/05_tests.sql).
All results are as expected on PostgreSQL 19.0.

| # | Operation | Result |
|---|---|---|
| 1 | A creates, updates, and deletes its own documents and sharing settings | All succeeded |
| 2 | B and C read explicitly shared document X | Both can read it |
| 3 | D reads document X | 0 rows |
| 4 | B reads document Y, which is outside the sharing scope | 0 rows |
| 5 | A revokes sharing to B and C | B and C receive 0 rows for document X |
| 6 | B changes `tenant_id` on a shared document | 0 rows affected; update denied |
| 7 | B creates, modifies, or deletes a sharing setting owned by A | Creation violates RLS `WITH CHECK`; modification and deletion affect 0 rows |
| 8 | B and C read attachments of a shared document | Both can read them |
| 9 | B and C read comments on a shared document | 0 rows due to the owner-only boundary |
| 10 | B updates shared `document_editable_content` under update sharing | 1 row updated |
| 11 | B updates `documents` and `document_attachments` | Both affect 0 rows |
| 12 | C updates `document_editable_content` with read sharing only | 0 rows affected |
| 13 | A shared parent document is accessed through `document_comments`, which has no sharing policy | 0 rows |
| 14 | D, which has no sharing relationship, and a context without a tenant ID attempt to read | 0 rows due to the database sharing boundary |
| 15 | Update sharing is added for B, then C and D attempt updates | C and D affect 0 rows |

Test 14 validates the database-side sharing-boundary result. Tenant-local user
permissions are not included in this example's database RLS; they are evaluated
by the application or separate [tenant-local RBAC](../tenant-rbac/README.md).

Run the tests with:

```sh
./run-tests.sh
```

Set `PGHOST` and `PGUSER` to change the host and user. The script drops and
recreates the existing `demo_authz_shared` database.

Each SQL file has the following role:

| File | Role |
|---|---|
| `01_role.sql` | Creates the shared `app_owner` and `app_runtime` roles for tenant isolation and sharing |
| `02_tenant-isolation-schema.sql` | Creates the base tenant-isolation schema |
| `03_tenant-shared-schema.sql` | Adds sharing-specific tables, functions, and RLS policies |
| `04_seed.sql` | Creates four tenants and shared and unshared test data |
| `05_tests.sql` | Validates 15 cases |

`01_role.sql` and `02_tenant-isolation-schema.sql` are symbolic links to the
[tenant isolation example](../tenant-isolation/sql/).

## Open Questions

- Whether tenant-local permissions for destination users should be enforced
  with RLS
- Whether access to the sharing table causes policy recursion or performance
  issues
