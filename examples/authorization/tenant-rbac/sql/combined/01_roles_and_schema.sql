-- Run as a database administrator.
-- First-time setup only; this file is not idempotent.
CREATE ROLE app_owner
    NOLOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOINHERIT NOBYPASSRLS;

CREATE ROLE app_runtime
    LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOINHERIT NOBYPASSRLS;

CREATE SCHEMA app AUTHORIZATION app_owner;

REVOKE ALL ON SCHEMA app FROM PUBLIC;
GRANT USAGE ON SCHEMA app TO app_runtime;

-- Set the password interactively after creation, for example:
--   \password app_runtime
