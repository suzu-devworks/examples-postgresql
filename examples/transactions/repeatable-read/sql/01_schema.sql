-- Run as a database administrator in demo_trans_isolation.
DROP TABLE IF EXISTS bids CASCADE;
DROP TABLE IF EXISTS products CASCADE;

CREATE TABLE products(
  product_id INTEGER PRIMARY KEY,
  price INTEGER NOT NULL
);

CREATE TABLE bids(
  bid_id TEXT PRIMARY KEY,
  product_id INTEGER REFERENCES products(product_id),
  bid_price INTEGER NOT NULL
);

GRANT USAGE ON SCHEMA public TO demo;
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE products TO demo;
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE bids TO demo;

INSERT INTO products(product_id, price)
  VALUES (1, 1000)
  ON CONFLICT (product_id)
  DO NOTHING;

DELETE FROM bids;
