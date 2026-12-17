# SERIALIZABLE

At this isolation level, concurrent transactions behave as though they were
executed in some serial order. If PostgreSQL detects a serialization anomaly,
it aborts one transaction and the application may need to retry it.

## Example

This example uses the `staff_schedule` table to manage staff shifts.

### Data model

```mermaid
erDiagram
    staff_schedule {
        text staff_id PK "Staff ID"
        date work_date "Work date"
        boolean day_shift "Day shift assigned"
        boolean night_shift "Night shift assigned"
    }
```

### Initial data

The current shifts are as follows:

```sql
SELECT * FROM staff_schedule;
```

```console
 staff_id | work_date  | day_shift  | night_shift
----------+------------+------------+-------------
 A        | 2026-05-01 | t          | f
 B        | 2026-05-01 | t          | f
 C        | 2026-05-01 | f          | t
(3 rows)
 ```

### Removing a day shift

 The following update allows a staff member to leave the day shift only when
 another staff member is still assigned to that shift on the same date.

```sql
UPDATE staff_schedule s
SET day_shift = FALSE
WHERE
  s.staff_id = :staff_id
  AND s.work_date = :work_date
  AND EXISTS (
    SELECT
      1
    FROM
      staff_schedule other
    WHERE
      other.work_date = s.work_date
      AND other.day_shift = TRUE
      AND other.staff_id <> s.staff_id
  );
```

### Behavior at other isolation levels

At an isolation level such as `READ COMMITTED`, the following sequence is
possible:

1. User A requests removal from the day shift. User B is still assigned to it,
   so User A's request is accepted.
2. At the same time, User B requests removal. User A is still assigned to the
   day shift in User B's view, so User B's request is also accepted.
3. Both updates can commit, leaving no staff member assigned to the day shift.

### Behavior at SERIALIZABLE

1. User A requests removal from the day shift. User B is still assigned to it,
   so the update affects one row.

   ```sql
   BEGIN TRANSACTION ISOLATION LEVEL SERIALIZABLE;
   UPDATE staff_schedule s
   SET day_shift = FALSE
   WHERE
     s.staff_id = 'A'
     AND s.work_date = '2026-05-01'
     AND EXISTS (
       SELECT
         1
       FROM
         staff_schedule other
       WHERE
         other.work_date = s.work_date
         AND other.day_shift = TRUE
         AND other.staff_id <> s.staff_id
     );
   ```

   ```console
   UPDATE 1
   ```

2. Before User A commits, User B makes the same request. User A is still
   assigned to the day shift in User B's snapshot, so the update affects one
   row.

   ```sql
   BEGIN TRANSACTION ISOLATION LEVEL SERIALIZABLE;
   UPDATE staff_schedule s
   SET day_shift = FALSE
   WHERE
     s.staff_id = 'B'
     AND s.work_date = '2026-05-01'
     AND EXISTS (
       SELECT
         1
       FROM
         staff_schedule other
       WHERE
         other.work_date = s.work_date
         AND other.day_shift = TRUE
         AND other.staff_id <> s.staff_id
     );
   ```

   ```console
   UPDATE 1
   ```

3. User A commits successfully.

   ```sql
   COMMIT;
   ```

   ```console
   COMMIT
   ```

4. User B attempts to commit, but PostgreSQL aborts the transaction because the
   two transactions cannot be represented in a serial order.

   ```sql
   COMMIT;
   ```

   ```console
   ERROR: could not serialize access due to read/write dependencies among transactions
   DETAIL: Reason code: Canceled on identification as a pivot, during commit attempt.
   HINT: The transaction might succeed if retried.
   ```

At `SERIALIZABLE`, PostgreSQL detects this unsafe dependency and aborts one
transaction rather than allowing a result that would violate serializable
execution. The application can safely retry the aborted transaction.
