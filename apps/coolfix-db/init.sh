#!/bin/sh
# Creates the coolfix role and database next to LiteLLM's, then applies the schema. Safe to re-run.
set -e

export PGPASSWORD="$POSTGRES_PASSWORD"
psql -h postgres -U litellm -d postgres -v ON_ERROR_STOP=1 -v pw="$COOLFIX_DB_PASSWORD" <<'SQL'
SELECT 'CREATE ROLE coolfix LOGIN' WHERE NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'coolfix') \gexec
ALTER ROLE coolfix PASSWORD :'pw';
SELECT 'CREATE DATABASE coolfix OWNER coolfix' WHERE NOT EXISTS (SELECT FROM pg_database WHERE datname = 'coolfix') \gexec
SQL

export PGPASSWORD="$COOLFIX_DB_PASSWORD"
psql -h postgres -U coolfix -d coolfix -v ON_ERROR_STOP=1 -f /schema.sql
echo "coolfix database ready"
