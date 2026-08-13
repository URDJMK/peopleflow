# Load .env into every recipe's shell as real env vars. Without this, a
# recipe referencing $MIGRATE_DATABASE_URL below would see an unbound
# variable — just does NOT read .env on its own (confirmed live, L12).
set dotenv-load

# Run `just` with no args to list recipes. More recipes (seed, gateway, web,
# e2e) get added as the lessons that need them arrive — no point stubbing
# commands for code that doesn't exist yet.
default:
    @just --list

# Start Postgres in the background and block until it reports healthy.
db-up:
    docker compose up -d postgres
    docker compose exec postgres sh -c 'until pg_isready -U peopleflow -d peopleflow; do sleep 0.5; done'

# Stop the container. The named volume survives this (proven in L04) —
# use db-reset instead if you actually want to wipe the data.
db-down:
    docker compose down

# Wipe the volume and start clean — for when migrations or seed data
# get into a state you don't want to debug.
db-reset:
    docker compose down -v
    just db-up

# Follow Postgres's log stream. Ctrl-C detaches without stopping the container.
db-logs:
    docker compose logs -f postgres

# Open a plain Unix shell INSIDE the running postgres container — for poking
# at files or processes. For SQL, use `just psql` below instead.
db-shell:
    docker compose exec postgres sh

# Open a psql shell against the dev database.
psql:
    docker compose exec postgres psql -U peopleflow -d peopleflow

# Apply pending migrations as pf_migrator — the only role with DDL rights
# on these tables (L12). Explicit --database-url, NOT bare `sqlx migrate
# run`, because bare would fall back to $DATABASE_URL, which is now
# pf_app and has no CREATE/ALTER/DROP privileges at all.
db-migrate:
    sqlx migrate run --source db/migrations --database-url "$MIGRATE_DATABASE_URL"

# Audit the FULL commit history for leaked secrets — deliberately broader
# than the pre-commit hook, which only checks what's staged right now.
# Run this after cloning, and periodically, not just before a commit.
secrets-scan:
    gitleaks detect --source . --config .gitleaks.toml -v
