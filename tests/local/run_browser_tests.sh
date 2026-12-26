#!/usr/bin/env bash
# Browser tests of the real app against a throwaway local database.
# Needs: PG* variables, postgrest on PATH (or POSTGREST=...), node with playwright,
# SUPABASE_JS=path to @supabase/supabase-js/dist/umd/supabase.js. Optional APP_DIR to test another copy of the app.
set -euo pipefail
cd "$(dirname "$0")/../.."
DB=${TEST_DB:-it_browser}; RP=${REST_PORT:-3100}; export JWT_SECRET="local-test-secret-local-test-secret-1234"
export PGOPTIONS="-c client_min_messages=warning"
psql -X -q -d postgres -c "drop database if exists $DB with (force)" -c "create database $DB"
psql -X -q -v ON_ERROR_STOP=1 -d $DB -f tests/local/supabase_stub.sql -f "${SCHEMA:-schema.sql}" -f tests/local/seed_browser.sql
unset PGOPTIONS
cat >/tmp/$DB.conf <<C
db-uri = "postgres://$PGUSER@/$DB?host=$PGHOST&port=$PGPORT"
db-schemas = "public"
db-anon-role = "anon"
db-max-rows = 1000
jwt-secret = "$JWT_SECRET"
server-port = $RP
C
export USERS='{"owner@shop.ph":"00000000-0000-0000-0000-00000000000a","ana@shop.ph":"00000000-0000-0000-0000-00000000000c","stan@shop.ph":"00000000-0000-0000-0000-00000000000d"}'
export PORT=${PORT:-8090} PGRST="http://127.0.0.1:$RP"
"${POSTGREST:-postgrest}" /tmp/$DB.conf >/tmp/$DB.log 2>&1 & P1=$!
node tests/local/server.js >/tmp/$DB-server.log 2>&1 & P2=$!
trap 'kill $P1 $P2 2>/dev/null || true' EXIT
for i in $(seq 40); do curl -sf -o /dev/null http://127.0.0.1:$RP/ && curl -sf -o /dev/null http://127.0.0.1:$PORT/ && break; sleep .25; done
DB=$DB node "${TESTS:-tests/local/browser_tests.js}"
[ -n "${TESTS:-}" ] || { DB=$DB node tests/local/roles_browser_tests.js; DB=$DB node tests/local/cashier_screen_tests.js; }
