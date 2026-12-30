# Audit Logging in PostgreSQL

This directory explores how to preserve table change history for auditing and investigation.
It also retains alternatives and rejected approaches while the recommended design is being tested,
so the reasoning behind design decisions can be revisited.

The PostgreSQL-specific implementation may change if testing reveals constraints.

See [Auditing Patterns](../README.md) for the shared scope and division of responsibilities.

## Background and Requirements

The original goal is to record database changes without requiring each application feature to
implement its own auditing logic. Audit records are written in the same transaction as the
changes to the target data.

The following requirements guide the discussion:

- Record the history of `INSERT`, `UPDATE`, and `DELETE` operations for each table.
- Record changes in a form useful for auditing and investigation.
- Identify records created in the same transaction as part of the same group.
- Identify the application user who made a change.
- Record changes at the database layer even when they bypass normal application processing.
- Explore how to represent a `DELETE` followed by an `INSERT` as an update.
- Determine a retention period and an efficient way to delete expired records.

The scope is to preserve row-level changes and the transaction context available to the database
as evidence.

## Terminology

| Term | Meaning |
| --- | --- |
| Audit event | A history record representing one logical database change |
| Database row change | A physical `INSERT`, `UPDATE`, or `DELETE` detected by a trigger |
| Transaction group | The audit events written by one database transaction |
| PostgreSQL transaction ID | The 64-bit `xid8` returned by `pg_current_xact_id()`; used to group records from one transaction |
| Business change | One operation from the user's perspective; it may change multiple database rows |
| Logical row identifier | A key used to determine whether a row reinserted after deletion represents the same business data |
| Retention period | The period during which audit records remain available for reference |

A transaction group and a business change are not necessarily the same. For example, one application
request might use several transactions, or one transaction might contain unrelated operations.
The database should not infer meaning it cannot determine; it should explicitly preserve the
available grouping information.

## Approaches Considered

### Audit Log Storage

Temporal and Flashback features provided by database products are outside the scope of this
storage discussion. They depend heavily on the product and configuration and can be addressed
separately if needed.

Change data capture (CDC) is not a history storage method; it detects changes and forwards them
to a destination. It is therefore considered under “Change Recording Methods” below, but it is
outside the initial sample because it does not write logs in the same transaction.

| Approach | Advantages | Disadvantages | Status |
| --- | --- | --- | --- |
| Add revision rows to the original table | Keeps current and past versions in the same table and allows point-in-time queries | Every query for current rows needs a history-state condition; stable references to current rows are also more complex | Out of scope |
| Add validity-period columns to the original table | Can retain values for each validity period, including future settings | Validity periods, update times, and correction times are different concepts; this does not automatically provide audit logging | Deferred |
| Create a dedicated history table with typed columns for each target table | Retains typed columns and makes useful indexes easier to define | Requires a history table and migration logic for each table | Out of scope |
| Create a history table per domain that stores row images as `jsonb` | Can handle many tables and preserve complete before-and-after images | Column-level queries and foreign-key-like relationships are less convenient | Verified in the sample |

PostgreSQL's `jsonb` can store values from different tables, making a generic table suitable for
this repository's experiments. However, it is not necessarily optimal for applications that
frequently query history columns or join history to other tables.

Only the validity-period approach is deferred in this table. Its ability to retain future settings
is a distinctive advantage. Although it is separate from auditing, it merits further consideration
as a design approach for reference tables.

### Change Recording Methods

| Approach | Advantages | Disadvantages | Status |
| --- | --- | --- | --- |
| Database triggers | Independent of application logic and change paths; can cover direct SQL | PostgreSQL-specific; the actor and operation reason must be supplied separately | Provisional candidate |
| Application service | Can capture the user, reason, and application context directly | Depends on application update paths; changes outside shared logic, such as direct SQL or migration processing, can be missed | Out of scope |
| Stored procedures | Centralizes update and audit entry points; can receive actor and reason as arguments | Supporting arbitrary update conditions, columns, bulk updates, and partial updates adds API and maintenance complexity | Out of scope |
| Change data capture (CDC) | Can forward committed changes to an audit log without modifying application updates | Runs in a separate transaction from the source data; requires capture infrastructure and separate links to users and business meaning | Deferred |

#### Database Triggers

Triggers make it easier to record row-level audit events even when changes come through unusual SQL
paths. However, the database cannot always identify the actor from its own information; actor context
must be supplied separately through the connection or transaction.

A reusable trigger function records events in the same transaction as the target data change.
If the business transaction rolls back, the corresponding audit records also roll back.

#### Application Service

Incorporating audit logging into business processing allows the user, operation reason, API, and
other context to be recorded directly. However, direct SQL, migrations, and operational tools
that bypass the shared service can miss records. The implementation also depends on application
design and update paths, so this topic excludes it in favor of database-side recording.

#### Stored Procedures

If direct updates are prohibited and stored procedures are the only update entry point, updates and
audit recording can be centralized. Accepting arbitrary update conditions and columns increases
the number of arguments and procedures and complicates maintenance. This topic therefore excludes
that approach.

#### Change Data Capture (CDC)

CDC can obtain committed change events and `INSERT` them into an audit log. However, it processes
changes after the source data commits, so atomicity between the source data and audit log is not
guaranteed. Duplicate delivery, CDC outages, and links to user information must also be considered.
The feature is not yet sufficiently understood; it remains deferred pending further investigation
of its characteristics and suitability.

The recording method remains open for discussion, but the initial executable sample verifies
the trigger approach.

### What to Record

| Approach | Advantages | Disadvantages |
| --- | --- | --- |
| Record the operation and complete before-and-after rows | Makes it easy to reconstruct the state at that time | Increases record size and duplication of sensitive information |
| Record the after image for `INSERT` and `UPDATE`, and the before image for `DELETE` | Retains the state needed for each operation and can reduce storage compared with complete before-and-after images | Previous `UPDATE` values require following earlier audit records |
| Record only the difference between before and after | Can reduce storage and makes changed fields clear | More sensitive to schema changes; reconstructing the state at that time requires additional processing |

With complete row images, the basic shape for each event is as follows:

| Event | Before image | After image |
| --- | --- | --- |
| `INSERT` | `NULL` | Inserted row |
| `UPDATE` | Row before the update | Row after the update |
| `DELETE` | Deleted row | `NULL` |

Comparing only row-image storage, before-and-after images increase storage relative to after-only
images in proportion to `UPDATE` operations. Even if all operations are updates, the maximum is
approximately twice as much. Actual logs also contain common information such as timestamps and
source identifiers, so the difference across complete logs is smaller. Nevertheless, duplication
can matter when rows are large and only a few columns are updated frequently.

For `UPDATE`, both before and after images are retained. Recording only changed columns loses
context and requires the schema migration history when interpreting the record later.

The generic history table in the initial sample stores the following information:

| Column purpose | Example |
| --- | --- |
| Audit log identification | Log ID and timestamp |
| Source identification | Schema, table, primary key, or logical row identifier |
| Change details | Operation, before image, and after image |
| Transaction context | PostgreSQL transaction ID |
| Actor context | Application user and database role |
| Retention-management metadata | Partition boundaries derived from the event timestamp |

Sensitive values require a separate policy. If a source table contains passwords, tokens, secrets,
or values that must not be copied to the audit store, storing entire rows is inappropriate.

## Transaction Grouping

Audit events within one database transaction do not necessarily correspond to one business
operation from the user's perspective. The following approaches compare how to group each.

| Approach | Assessment |
| --- | --- |
| PostgreSQL transaction ID only | Generated by the database, so it cannot be omitted; simple technical grouping |
| PostgreSQL transaction ID plus user and operation information | Makes it easier to identify the database transaction, actor, and operation context |
| Operation ID (UUID) | Can group one or more transactions as a business operation and be reused later; generation and propagation must be consistent |
| Allocate a database sequence from an audit transaction table | Can create a persistent audit-specific ID, but concurrency handling and triggers are more complex |

Additional information that is not part of the change itself, such as user ID, operation reason,
and request ID, is called “user and operation information” here.

The application sets actor context at the start of the transaction:

```sql
BEGIN;
SELECT set_config('app.user_id', 'user-123', true);
-- Business SQL
COMMIT;
```

The third argument, `true`, restricts the setting to the current transaction. Do not use settings
that are not transaction-local: leaving a value in the session could leak actor information into
the next request in a connection pool.

A database role that can execute arbitrary SQL can generally change custom configuration
parameters to a different value. The trigger records the value supplied by the application;
it does not authenticate that value.

### `xid8`

The PostgreSQL transaction ID is the 64-bit `xid8` returned by `pg_current_xact_id()`.

The older 32-bit `xid` wraps around and requires care when used as a persistent unique identifier.
`xid8` is a full transaction ID that avoids this wraparound issue, but it still does not uniquely
identify a business operation. Treat it as a technical ID for grouping rows in the same transaction.

### Operation ID (UUID)

A UUID can be used as an operation ID. The application or database can generate it, but the audit
log must use the same value. If multiple transactions represent one business operation, the
application must issue the ID and pass it to each transaction.

To group only one transaction, the database can generate a UUID at its start and set it as
`app.operation_id`:

```sql
BEGIN;
SELECT set_config('app.operation_id', gen_random_uuid()::text, true);
-- Business SQL
COMMIT;
```

UUIDs provide high practical uniqueness even when generated independently across nodes or
environments, but they do not mathematically guarantee no collisions. The generating layer and
the treatment of transactions without an ID must also be decided. Transaction-local settings
prevent operation IDs from leaking into the next pooled transaction.

The initial sample records PostgreSQL's `xid8`. An operation ID (UUID) can be added later if
database-only grouping is insufficient.

## History for Parent-Child Tables

Decide whether to record parent and child tables as independent histories or as a single set
centered on the parent. A `DELETE` followed by an `INSERT` is particularly common for child
tables, so this choice affects how history appears.

| Approach | Advantages | Disadvantages |
| --- | --- | --- |
| Record parent and child separately | Directly records actual row changes and allows reuse of generic triggers for each table | One business change can span multiple history records; matching child replacements requires comparing transactions or logical identifiers |
| Record the parent and children as a set | Shows the parent-child relationship as one snapshot at that time and can represent child replacements as a business change | Requires implementation for each parent-child structure; resaving the set even for small changes increases storage and retrieval costs |

Recording parent and child separately makes each row change visible. However, linking parent
updates and child additions or deletions by transaction does not necessarily present them as
one business update.

A parent-centered set can store a structure such as `{"parent": {...}, "children": [...]}`.
Even when a child `id` changes on each replacement, the before-and-after sets can be compared
using business order or keys. Determine the scope and normalization method so that partial
updates not involving children do not unnecessarily duplicate data.

When managing parent and children as a set, also verify that before-and-after states can be
retrieved starting from the parent, unnecessary child columns and generated IDs can be excluded
from comparisons, and concurrent updates to the same parent are handled consistently.

## `INSERT` Immediately After `DELETE`

There are two reasonable interpretations of this operation.

### Preserve Physical Events

Record `DELETE` and `INSERT` as separate events and link them through the transaction group.
This is the simplest and most direct representation of what PostgreSQL actually executed.

| Result | `DELETE` | `INSERT` |
| --- | --- | --- |
| Audit history | 1 event | 1 event |
| Complexity | Low | Low |
| Interpretation | Requires knowing the application's processing pattern | Requires knowing the application's processing pattern |

This is provisionally the default: it preserves the actual database operations without guessing
in the trigger.

### Combine into One Logical Change

If `DELETE` is followed by `INSERT` for the same logical row identifier in one transaction,
record it as one logical `UPDATE` event.

This requires:

- Obtaining the first before image and the final after image.
- Providing a stable primary key or business key.
- Using deferred execution or processing at transaction completion.
- Defining treatment for unchanged values and for `DELETE` after `INSERT`.
- Verifying concurrency and performance when replacing multiple rows.

This is feasible, but it hides physical database operations and adds components. It is best
treated as a separate extension rather than the default.

For a parent whose children are regularly replaced, an aggregate snapshot centered on the
parent is another option. It can make business changes easier to understand, but duplicates
data and requires all participating parent-child tables to be handled consistently.

## Aggregating Parent-Child History with Deferred Triggers

PostgreSQL's deferrable constraint triggers (`CONSTRAINT TRIGGER` with `DEFERRABLE`) can generate
history after all parent-child changes have completed. Ordinary `AFTER` triggers run at each row
change and can capture intermediate states during child replacement. A deferred trigger can
inspect the final parent-child state at transaction completion.

| Area | Expected behavior | Caveat |
| --- | --- | --- |
| Execution timing | Can build history from the state at transaction completion | `SET CONSTRAINTS ... IMMEDIATE` can cause earlier execution |
| Parent-child aggregation | Can combine multiple child changes for one parent ID into one history record | The parent ID must be collected even when only children change |
| Preserving the before state | The affected parent ID can be staged in a work table and combined with the after state at transaction completion | The before set must also be obtained or staged before the deferred trigger runs |
| Replacement within one transaction | Can record the final state, together with the before state, instead of intermediate `DELETE` and `INSERT` states | The current implementation records one event even when before and after match. Suppressing unchanged sets is not implemented and would require normalizing child order and temporary generated values |
| Failures and rollback | Source data and audit logs can be processed in the same transaction | An error during deferred execution can fail the commit |

Only `AFTER` row-level constraint triggers can be deferred. A deferred setting alone does not
automatically aggregate history. The before state must be preserved separately, and both parent
and child changes must identify the same parent ID. See [Sample Implementations](#sample-implementations)
for details and [Verification Results](#verification-results) for verified behavior.
Concurrent updates and large data sets remain in [Additional Verification Candidates](#additional-verification-candidates).

## Retention and Deletion

Retention cannot be determined from the storage method alone. It must be decided from operational,
legal, and business requirements.

Partitioning an audit table by event timestamp allows expired data to be deleted in predictable steps.
The partition interval depends on update frequency and volume as well as retention; it need not
be the same for every audit log.

| Approximate update frequency | Partition interval |
| --- | --- |
| Low | Choose a period such as six months or a year to avoid too many managed objects |
| Medium | Quarterly partitions balance deletion units and management cost |
| High | Monthly or daily partitions limit the volume and maintenance time per partition |

1. Create future partitions in advance.
2. Detect partitions that are outside the retention period.
3. Detach and archive them if permitted by policy.
4. Delete partitions that are no longer needed.

Deleting by partition is often more efficient than deleting millions of rows individually.
The sample also verifies that foreign keys and retention indexes do not obstruct the chosen method.

The initial sample uses quarterly partitions to reduce the operational cost of creating and
deleting monthly partitions.

## Security Considerations

- Prevent the application runtime role from reading, updating, or deleting audit records.
- Grant direct audit-table permissions only to the necessary write and read roles.
- Set an explicit, safe `search_path` on `SECURITY DEFINER` trigger functions.
- Do not use function owner roles for normal application connections.
- Define a separate operational audit policy for direct changes by privileged administrators.
- `TRUNCATE` does not fire row triggers; prohibit it if audit completeness is required.
- Apply masking or an explicit column-exclusion policy to sensitive row images.

## Sample Implementations

```mermaid
erDiagram
    customer_profiles ||--o{ customer_profile_logs : records
    customer_profiles ||--o{ customer_contacts : has
    customer_contacts ||--o{ customer_profile_logs : records
    projects ||--o{ project_members : contains
    projects ||--o{ project_logs : snapshots
    shipments ||--o{ shipment_items : contains
    shipments ||--o{ shipment_change_queue : stages
    shipments ||--o{ shipment_logs : aggregates

    customer_profiles {
        uuid id PK
        text display_name
        text email
    }

    customer_contacts {
        text contact_code PK
        uuid customer_id FK
        text channel
        text address
    }

    customer_profile_logs {
        bigint log_id PK
        timestamptz occurred_at PK
        name schema_name
        name table_name
        text row_id
        text operation
        jsonb before_image
        jsonb after_image
        xid8 transaction_id
        text actor_id
        name database_role
    }

    projects {
        uuid id PK
        text name
        text status
    }

    project_members {
        uuid project_id PK, FK
        uuid id PK
        text member_name
        text responsibility
    }

    project_logs {
        bigint log_id PK
        timestamptz occurred_at
        uuid project_id
        name changed_table
        text operation
        jsonb parent_snapshot
        xid8 transaction_id
    }

    shipments {
        uuid id PK
        text destination
        text status
    }

    shipment_items {
        uuid shipment_id PK, FK
        text item_code PK
        integer quantity
    }

    shipment_change_queue {
        xid8 transaction_id PK
        uuid shipment_id PK
        jsonb before_snapshot
    }

    shipment_logs {
        bigint log_id PK
        timestamptz occurred_at
        uuid shipment_id
        jsonb before_snapshot
        jsonb after_snapshot
        xid8 transaction_id
    }
```

> [!NOTE]
> `name` in the ER diagram is PostgreSQL's system string type for identifiers such as table
> and role names. With the default configuration, it can hold up to 63 bytes. Use `text` for
> ordinary business names.

History tables are created per domain rather than sharing one audit table across all domains.

1. `customer_profiles` and `customer_contacts` store complete before-and-after row images as
   `jsonb` in the same `customer_profile_logs` table. It is a generic history table for the
   customer domain; `schema_name`, `table_name`, and `row_id` identify the source. The primary
   keys use `UUID` and `TEXT`, respectively, and trigger arguments specify the key column.
2. `projects` and `project_members` store each changed row and a parent-centered
   `project_logs.parent_snapshot`. History is queried using the parent ID.
3. Both `shipments` and `shipment_items` have triggers. The `BEFORE` trigger stores the first
   state in `shipment_change_queue`, keyed by transaction ID and parent ID. The deferred
   constraint trigger stores the after state in `shipment_logs`, combining multiple changes to
   the same parent into one event.

## Roles

Business data and audit data have separate owner and runtime roles.

| Role | Type | Permissions |
| --- | --- | --- |
| `app_owner` | `NOLOGIN` | Owns the `app` schema and business tables |
| `app_runtime` | `LOGIN` | Can operate on business tables but cannot access audit tables |
| `audit_owner` | `NOLOGIN` | Owns the `audit` schema, audit tables, and audit functions |
| `audit_runtime` | `LOGIN` | Can read audit history but cannot insert, update, or delete it |

`app_owner` is granted only `USAGE` on the `audit` schema and `EXECUTE` on the trigger functions
needed to create triggers. It has no direct permissions on audit tables. `audit_owner` receives
the read permissions needed on business tables to build snapshots.

Audit functions use `SECURITY DEFINER` and an explicit `search_path`. This includes functions
that write to audit tables and functions that read snapshots. The functions use `SESSION_USER`
to record the actual login role.

## Verification Results

The following are the results from [`04_tests.sql`](./sql/04_tests.sql). The numbers correspond
to test numbers in the SQL; all results matched expectations.

| # | Group | Operation | Result |
| --- | --- | --- | --- |
| 1 | Generic history | `INSERT` records the after image and row identifier | Pass |
| 2 | Generic history | `UPDATE` records both before and after images | Pass |
| 3 | Generic history | `DELETE` records the before image | Pass |
| 4 | Generic history | `DELETE` followed by `INSERT` records both physical events | Pass |
| 5 | Generic history | Two customer-domain tables share the log and transaction, and identical `row_id` values remain distinguishable | Pass |
| 6 | Transactions and permissions | Multiple events in the same transaction share the same `xid8` | Pass |
| 7 | Transactions and permissions | Rollback removes both the source changes and audit events | Pass |
| 8 | Transactions and permissions | `SET LOCAL` actor context does not leak into the next transaction | Pass |
| 9 | Transactions and permissions | `app_runtime` cannot read audit tables; `audit_runtime` can only read them | Pass |
| 10 | Parent-child history | Parent-child changes are verified as snapshots keyed by parent ID | Pass |
| 11 | Parent-child history | Deferred triggers combine multiple parent-child changes into one history record | Pass |
| 12 | Parent-child history | Deferred triggers record the final transaction state rather than an intermediate state | Pass |
| 13 | Parent-child history | `SET CONSTRAINTS ALL IMMEDIATE` causes neither duplicate nor missing history | Pass |
| 14 | Partitions | Adding a new quarterly partition as `audit_owner` switches the destination | Pass |
| 15 | Partitions | `audit_owner` can detach and delete an expired partition | Pass |

In deferred-trigger test 13, `SET CONSTRAINTS ALL IMMEDIATE` causes subsequent changes to
be finalized at each operation. Changes to the same parent then produce separate events, so
history is split at explicit finalization points.

Run the following command from this directory:

```sh
./run-tests.sh
```

The connection host and user can be changed with `PGHOST` and `PGUSER`. The script drops and
recreates the existing `demo_audit_log` database.

## Additional Verification Candidates

After verifying basic behavior, the following items should be checked before adoption.

| Verification candidate | Purpose |
| --- | --- |
| Recording order for concurrent transactions that change the same parent | Verify that the history does not contradict business change order |
| Snapshot generation time and storage when replacing many child rows | Verify that performance and storage use are acceptable in production |
| Reconstructing history when sensitive columns are omitted or masked | Verify that the required state can be tracked while limiting sensitive information |
| Automated partition creation and detachment | Verify safe, continuous retention management |

## Open Questions

The following items will be decided through executable tests or operational judgment:

- How to decide which tables and columns to include or exclude.
- How to handle secrets and personal information in row images.
- What retention period is required.
- Whether to expose complete `jsonb` when reading audit records or restrict it to necessary fields.
- Whether PostgreSQL's transaction ID is sufficient or a separate audit transaction table is needed.
