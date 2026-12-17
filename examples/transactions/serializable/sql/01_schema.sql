-- Run as a database administrator in demo_trans_isolation.
DROP TABLE IF EXISTS staff_schedule CASCADE;

CREATE TABLE staff_schedule(
  staff_id TEXT PRIMARY KEY,
  work_date DATE NOT NULL,
  day_shift BOOLEAN NOT NULL,
  night_shift BOOLEAN NOT NULL
);

GRANT USAGE ON SCHEMA public TO demo;
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE staff_schedule TO demo;

DELETE FROM staff_schedule;
INSERT INTO staff_schedule(staff_id, work_date, day_shift, night_shift)
VALUES
  ('A', '2026-05-01', TRUE, FALSE),
  ('B', '2026-05-01', TRUE, FALSE),
  ('C', '2026-05-01', FALSE, TRUE);
