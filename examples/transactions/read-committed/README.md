# READ COMMITTED

At this isolation level, each command sees only committed data. Re-reading the
same row within one transaction may return a different value after another
transaction commits.

## Example

This example models event registration with an `events` table containing each
event's capacity and current number of applicants. An applicant can be added
only while the event has available capacity.

In this example, start a launcher in each of two terminals:

```bash
./examples/transactions/read-committed/start-session.sh
```

### Data model

```mermaid
erDiagram
    events {
        text event_id PK "Event ID"
        integer capacity "Maximum number of applicants"
        integer applicants "Number of applicants"
    }
```

### Transaction example

The following steps run in the two `psql` sessions opened by the launcher.

1. In Session A, User A confirms that the event has one place available.

   ```sql
   BEGIN;
   SELECT * FROM events WHERE event_id = 'party';
   ```C

   ```console
   BEGIN
   event_id | capacity | applicants
   ----------+----------+------------
   party    |       50 |         49
   (1 row)
   ```

2. User A increments the applicant count, but does not commit yet.

   ```sql
   UPDATE events
   SET applicants = applicants + 1
   WHERE event_id = 'party'
     AND applicants < capacity;
   ```

   ```console
   UPDATE 1
   ```

3. In Session B, User B checks the event before User A commits and sees the
   previously committed value.

   ```sql
   BEGIN;
   SELECT * FROM events WHERE event_id = 'party';
   ```

   ```console
   BEGIN
   event_id | capacity | applicants
   ----------+----------+------------
   party    |       50 |         49
   (1 row)
   ```

4. User B attempts to increment the applicant count. Because User A holds a row
   lock, Session B waits.

   ```sql
   UPDATE events
   SET applicants = applicants + 1
   WHERE event_id = 'party'
     AND applicants < capacity;
   ```

5. In Session A, User A commits the transaction.

   ```sql
   COMMIT;
   ```

   ```console
   COMMIT
   ```

6. User A's commit releases the row lock, so Session B resumes. Under `READ
   COMMITTED`, the `UPDATE` rechecks its `WHERE` condition against the updated
   row. The event is now full, so the update affects no rows.

   ```console
   UPDATE 0
   ```

At `READ COMMITTED`, the first transaction to update a row holds a lock on that
row until it ends. A conflicting update waits for the lock and then rechecks
the row's current committed value.
