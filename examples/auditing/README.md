# Auditing Patterns

This directory explores ways to preserve database change history for auditing and investigation.
Each pattern includes design notes and an executable PostgreSQL example.

| Pattern | Description | Status |
| --- | --- | --- |
| [Audit log](./audit-log/README.md) | Records row changes and transaction context in the database | SQL sample available |

## Scope

This directory covers patterns for recording database changes in a form that can be used for auditing and
investigation. Each sample describes the operations it covers, what it stores, and how it is implemented.

Audit logs are not a replacement for backups, event sourcing, or change data capture (CDC).
These approaches serve different purposes and can be used together when needed.

## Responsibilities for Auditing

Distinguish changes that the database can detect from business operations known to the application.
Event descriptions shown to users and long-term retention policies may be better managed by the
application or a dedicated auditing service.

The following table provides guidance on responsibilities.

| Area | Primary responsibility | Reason |
| --- | --- | --- |
| Row changes | Database | Detects changes independently of application processing paths |
| Transaction context | Database | Identifies the transaction that wrote each audit record |
| Business operation context | Application | A single user operation can span multiple rows or transactions |
| Retention and archiving | Operations and application | Requirements vary with legal obligations, organizational policies, and storage constraints |
| Access to audit information | Database and application | Read permissions and user interfaces must be restricted independently of write permissions |

## Security Considerations

- Do not use audit records as the only copy of data required for recovery.
- Separate read and write permissions for audit records and limit them to the necessary users and roles.
- Define how to handle operations not covered by ordinary change history, such as privileged-role actions and schema changes.
- Do not copy secrets or unnecessary personal information into audit records.
- Define and test retention, archiving, and deletion policies before production use.
