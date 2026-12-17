# REPEATABLE READ

At this isolation level, all queries in a transaction use the same snapshot.
Re-reading a row returns the same committed value even if another transaction
updates it.

## Example

This example uses `products` and `bids` tables to process bids in an online
auction.

User A submits a bid that is 100 yen higher than the reference price in the
`products` table.

### Data model

```mermaid
erDiagram
    products {
        integer product_id PK "Product ID"
        integer price "Reference price"
    }
    bids {
        text bid_id PK "Bid ID"
        integer product_id FK "Product ID"
        integer bid_price "Bid price"
    }
    products ||--o{ bids : "Bids on products"
```

### Transaction example

1. In one session, User A starts a `REPEATABLE READ` transaction and reads the
   reference price. The initial price is 1,000 yen.

   ```sql
   BEGIN TRANSACTION ISOLATION LEVEL REPEATABLE READ;
   SELECT * FROM products;
   ```

   ```console
   BEGIN
    product_id | price
   ------------+-------
             1 |  1000
   (1 row)
   ```

2. In another session, User B updates the reference price to 100,000 yen.

   ```sql
   UPDATE products SET price = 100000 WHERE product_id = 1;
   ```

   ```console
   UPDATE 1
   ```

3. User A submits a bid. The `INSERT` reads the original 1,000-yen value from
   User A's transaction snapshot.

   ```sql
   INSERT INTO bids (bid_id, product_id, bid_price)
   SELECT 'A', product_id, price + 100 FROM products WHERE product_id = 1;
   COMMIT;
   ```

   ```console
   INSERT 0 1
   COMMIT
   ```

4. The `bids` table shows that User A's bid was based on the 1,000-yen price.

   ```sql
   SELECT * FROM bids WHERE bid_id = 'A';
   ```

   ```console
   bid_id | product_id | bid_price
   -------+------------+-----------
   A      |          1 |      1100
   (1 row)
   ```

5. After User A commits, a new query uses a new snapshot and sees the updated
   price of 100,000 yen.

   ```sql
   SELECT * FROM products WHERE product_id = 1;
   ```

   ```console
   product_id | price
   ------------+--------
             1 | 100000
   (1 row)
   ```
