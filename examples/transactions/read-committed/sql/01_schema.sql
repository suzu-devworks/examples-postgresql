-- Run as a database administrator in demo_trans_isolation.
DROP TABLE IF EXISTS events CASCADE;

CREATE TABLE events(
  event_id TEXT PRIMARY KEY,
  capacity INTEGER NOT NULL,
  applicants INTEGER NOT NULL DEFAULT 0
);

GRANT USAGE ON SCHEMA public TO demo;
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE events TO demo;

INSERT INTO events(event_id, capacity, applicants)
  VALUES ('party', 50, 49)
  ON CONFLICT (event_id)
  DO UPDATE SET
    applicants = 49;
