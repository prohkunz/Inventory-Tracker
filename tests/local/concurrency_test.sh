#!/usr/bin/env bash
# Many tills at once: no oversell, no deadlock, no duplicate sale, one void, one receive.
# Runs on the it_migrated database left behind by run_sql_tests.sh.
set -euo pipefail
export PGOPTIONS="-c client_min_messages=warning"
DB=it_migrated; O="set request.jwt.claim.sub='00000000-0000-0000-0000-00000000000a'; set role authenticated;"
one() { psql -X -qAt -d $DB -c "$1"; }
ST=$(one "select store_id from products where id='10000000-0000-0000-0000-000000000001'")
one "delete from products where name in ('RaceA','RaceB');
 insert into products (id,store_id,name,quantity,price) values ('12000000-0000-0000-0000-000000000001','$ST','RaceA',30,10),('12000000-0000-0000-0000-000000000002','$ST','RaceB',30,10)"
A='{"product_id":"12000000-0000-0000-0000-000000000001","quantity":1,"unit_price":10,"line_total":10}'
B='{"product_id":"12000000-0000-0000-0000-000000000002","quantity":1,"unit_price":10,"line_total":10}'
T=$(mktemp -d)
for i in $(seq 40); do
  [ $((i%2)) = 0 ] && L="[$A,$B]" || L="[$B,$A]"          # opposite order on purpose
  psql -X -qAt -d $DB -c "$O select record_sale_v3('$ST','$L','[{\"method\":\"cash\",\"amount\":20}]',0,'','race')" >"$T/s$i" 2>&1 &
done; wait
ok=$(grep -lE '^[0-9a-f-]{36}$' "$T"/s* | wc -l); short=$(grep -l 'Not enough stock' "$T"/s* | wc -l)
[ "$ok" = 30 ] && [ "$short" = 10 ] || { echo "FAIL race: ok=$ok short=$short"; cat "$T"/s* | sort | uniq -c | sort -rn | head -3; exit 1; }
[ "$(one "select string_agg(quantity::text,',') from products where name like 'Race%'")" = "0,0" ] || { echo "FAIL stock not 0,0"; exit 1; }
echo "PASS: 40 tills selling 30 pieces: 30 sold, 10 refused, no deadlock, stock 0"
one "update products set quantity=5 where name='RaceA'"; K=$(one "select gen_random_uuid()")
for i in $(seq 12); do psql -X -qAt -d $DB -c "$O select record_sale_v3('$ST','[$A]','[{\"method\":\"cash\",\"amount\":10}]',0,'','','$K')" >"$T/k$i" 2>&1 & done; wait
[ "$(cat "$T"/k* | sort -u | wc -l)" = 1 ] && [ "$(one "select quantity from products where name='RaceA'")" = 4 ] || { echo "FAIL duplicate key"; cat "$T"/k*; exit 1; }
echo "PASS: same sale sent 12 times at once is recorded once"
S=$(one "select id from sales where client_key='$K'")
for i in $(seq 8); do psql -X -qAt -d $DB -c "$O select void_sale('$S')" >"$T/v$i" 2>&1 & done; wait
[ "$(one "select quantity from products where name='RaceA'")" = 5 ] || { echo "FAIL double void"; exit 1; }
echo "PASS: 8 simultaneous voids return the stock once"
P=$(one "$O select save_po('$ST',null,'60000000-0000-0000-0000-000000000001','','[{\"product_id\":\"12000000-0000-0000-0000-000000000001\",\"quantity\":7}]')")
for i in $(seq 8); do psql -X -qAt -d $DB -c "$O select receive_po('$P')" >"$T/r$i" 2>&1 & done; wait
[ "$(one "select quantity from products where name='RaceA'")" = 12 ] || { echo "FAIL double receive"; exit 1; }
echo "PASS: 8 simultaneous receives add the stock once"
rm -rf "$T"
