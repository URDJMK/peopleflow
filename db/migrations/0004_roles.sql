-- Three roles, three jobs. Passwords below are dev-only placeholders —
-- this database only ever exists as a local Docker container (L02),
-- never reachable over any network, same precedent as docker-compose.yml's
-- already-public POSTGRES_PASSWORD. A real deployed environment would
-- never manage passwords this way — that's a later, separate concern.

DO $$
BEGIN
    IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'pf_migrator') THEN
        CREATE ROLE pf_migrator LOGIN PASSWORD 'pf_migrator_dev_only';
    END IF;
END
$$;

DO $$
BEGIN
    IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'pf_app') THEN
        CREATE ROLE pf_app LOGIN PASSWORD 'pf_app_dev_only';
    END IF;
END
$$;

DO $$
BEGIN
    IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'pf_readonly') THEN
        CREATE ROLE pf_readonly LOGIN PASSWORD 'pf_readonly_dev_only';
    END IF;
END
$$;

-- pf_migrator owns the schema going forward — DDL on these tables now
-- requires being pf_migrator (or a superuser), never pf_app.
ALTER TABLE station OWNER TO pf_migrator;
ALTER TABLE tap_observation OWNER TO pf_migrator;
ALTER TABLE hourly_profile OWNER TO pf_migrator;

-- So pf_migrator can create tables in future migrations too (Postgres 15+
-- no longer grants this on `public` by default).
GRANT CREATE ON SCHEMA public TO pf_migrator;

-- pf_app: the routine, continuously-running app connection.
GRANT SELECT, INSERT, UPDATE ON station, tap_observation TO pf_app;
GRANT SELECT ON hourly_profile TO pf_app;

-- pf_readonly: read-only, for anything that should never be able to write
-- at all (future dashboards, ad-hoc reporting connections).
GRANT SELECT ON station, tap_observation, hourly_profile TO pf_readonly;

-- Tables created by FUTURE migrations (0005+) inherit the same grants
-- automatically, so nobody has to remember to re-GRANT after every new
-- table. Only covers pf_app's general case (SELECT/INSERT/UPDATE) — a
-- table needing hourly_profile's more restrictive treatment would still
-- need its own explicit GRANT, the same way hourly_profile does above,
-- since ALTER DEFAULT PRIVILEGES only ever applies going forward, never
-- retroactively.
ALTER DEFAULT PRIVILEGES FOR ROLE pf_migrator IN SCHEMA public
    GRANT SELECT, INSERT, UPDATE ON TABLES TO pf_app;
ALTER DEFAULT PRIVILEGES FOR ROLE pf_migrator IN SCHEMA public
    GRANT SELECT ON TABLES TO pf_readonly;
