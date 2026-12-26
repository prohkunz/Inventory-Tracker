#!/usr/bin/env bash
# Runs every database test against throwaway local databases.
# Needs a local Postgres superuser connection through the usual PG* variables.
set -euo pipefail
cd "$(dirname "$0")/../.."
q() { psql -X -q -v ON_ERROR_STOP=1 "$@"; }
fresh() { psql -X -q -d postgres -c "drop database if exists $1" -c "create database $1"; q -d "$1" -f tests/local/supabase_stub.sql; }
export PGOPTIONS="-c client_min_messages=warning"

echo "== 1. existing single-store database -> migration (run twice) -> tests"
fresh it_migrated
sed '/^-- MULTI-STORE (identical/,$d' schema.sql > /tmp/it_base.sql
q -d it_migrated -f /tmp/it_base.sql
# stand-in for the original record_sale (v1), which migration 002 expects to exist
q -d it_migrated -c "create function public.record_sale(p_items jsonb, p_payments jsonb, p_discount numeric default 0, p_discount_note text default '', p_note text default '') returns uuid language sql as 'select null::uuid'"
q -d it_migrated -f migrations/002_record_sale_v2_idempotent.sql
q -d it_migrated -f tests/local/seed_single_store.sql
for i in 1 2; do q -1 -d it_migrated -f migrations/20261105_multi_store.sql; q -1 -d it_migrated -f migrations/20261226_staff_roles.sql; done
export PGOPTIONS="-c client_min_messages=notice"
run() { local out; out=$(psql -X -q -v ON_ERROR_STOP=1 -d "$1" -f "$2" 2>&1) || { echo "$out" | tail -15; exit 1; }
        echo "   $2: $(grep -c 'PASS:' <<<"$out") checks passed"; }
run it_migrated tests/multi_store_tests.sql
run it_migrated tests/staff_roles_tests.sql
[ -f tests/integrity_tests.sql ] && run it_migrated tests/integrity_tests.sql


echo "== 2. schema.sql builds a new empty database (run twice) and matches the migrated one"
export PGOPTIONS="-c client_min_messages=warning"
fresh it_new
for i in 1 2; do q -1 -d it_new -f schema.sql; done
sig="select 'fn '||p.oid::regprocedure||' '||md5(p.prosrc) from pg_proc p where pronamespace='public'::regnamespace and proname !~ '^t_'
 union all select 'policy '||tablename||' '||policyname||' '||cmd||' '||coalesce(qual,'')||' '||coalesce(with_check,'') from pg_policies where schemaname='public'
 union all select 'col '||table_name||'.'||column_name||' '||data_type||' '||is_nullable from information_schema.columns where table_schema='public'
 union all select 'grant '||table_name||' '||grantee||' '||privilege_type from information_schema.role_table_grants where table_schema='public' and grantee in ('anon','authenticated')
 union all select 'trg '||event_object_table||' '||trigger_name from information_schema.triggers where trigger_schema='public' order by 1"
diff <(q -At -d it_migrated -c "$sig") <(q -At -d it_new -c "$sig") && echo "   schema.sql matches the migration"
echo "ALL DATABASE TESTS PASSED"
