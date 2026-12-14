# Authorization Patterns with PostgreSQL RLS

This directory explores access control with PostgreSQL Row-Level Security (RLS).
It includes design notes and sample implementations for each pattern below.

| Pattern | Description | Status |
|---|---|---|
| [Tenant Isolation](./tenant-isolation/README.md) | Isolates data by tenant | SQL examples available |
| [Tenant RBAC](./tenant-rbac/README.md) | Combines tenant isolation with role-based permissions | SQL examples are being cleaned up |
| [Cross-Tenant Sharing](./tenant-shared/README.md) | Shares selected data with other tenants | SQL examples available |
| [ReBAC](./rebac/README.md) | Explores relationship-based access control | SQL examples available |

## Basic Approach

These examples assume that a web application connects through a shared database role
and uses a connection pool. They do not create one PostgreSQL role (`CREATE ROLE`)
for each application user. That approach increases the number of roles with the user
count, adds operational overhead, and does not work well with connection pooling.

Instead, use the following approach:

1. The application connects through a shared database role.
2. It passes the required user and tenant IDs as session variables for each transaction.
3. RLS policies use those session variables to determine tenant boundaries.
4. Whether the database also evaluates application roles and permissions depends on
   the boundary to protect and the operational cost.

## Authorization Responsibilities and Design Decisions

It is common to store application-specific roles in tables while making authorization
decisions only in the application. For example, business rules for API execution,
screen visibility, approval flows, and state transitions may be easier to change when
the application evaluates them.

Enforcing those rules in the database can protect authorization logic from alternate
SQL paths and application defects, but it also introduces the following costs:

- Maintaining role and permission data, decision functions, and RLS policies
- Managing duplicate rules so application and database decisions remain consistent
- Migrating data, changing policies, and running regression tests when business rules change
- Implementing correct session-context setup and tests that detect missing context
- Checking performance when complex decisions run in RLS

Separating responsibilities can be easier to maintain than duplicating the same
detailed business rules in the database and application. Use the following
boundaries as a guide:

| Boundary | Primary Decision Point | Reason |
| --- | --- | --- |
| Tenant isolation | Database | It is a critical invariant: no SQL path should read or modify another tenant's data. |
| Basic table and command permissions | Database | They can be declared with `GRANT` and `REVOKE` and change relatively infrequently. |
| Ownership and stable CRUD permissions | Database and application | The database provides final defense; the application evaluates earlier and returns useful responses. |
| Screen visibility, approval flows, and complex state transitions | Application | These rules are close to the business domain and tend to change frequently. |

This favors placing stable, high-impact boundaries in the database. Database-level
defense is especially useful when multiple applications or administrative processes
access the same tables. If only trusted applications modify the data and access paths
are tightly controlled, also consider application-only evaluation.

The tenant RBAC example demonstrates how roles and permissions can also be enforced
in the database. It does not recommend moving every RBAC rule into RLS.

## Notes

- Roles that bypass RLS: superusers, roles with `BYPASSRLS`, and table owners
  when `FORCE ROW LEVEL SECURITY` is not set. Do not use these roles for
  application connections.
- Trust in session variables: if the application role can execute arbitrary SQL,
  values such as `app.user_id` can be changed. RLS is a layer of defense that assumes
  the application provides correct values; it does not replace application
  authorization checks. A stronger approach can read verified JWT claims from a
  trusted mechanism.
- Column-level control: RLS controls rows. Use column privileges with `GRANT` and
  `REVOKE` to control access to individual columns.
- Policy combination: `PERMISSIVE` policies (the default) are combined with OR, and
  `RESTRICTIVE` policies are combined with AND. At least one applicable
  `PERMISSIVE` policy and every applicable `RESTRICTIVE` policy must pass.
  Define mandatory conditions in `RESTRICTIVE` policies.
