-- Money and stock integrity checks. Runs after multi_store_tests.sql on the same
-- throwaway database (uses its t_assert / t_fails helpers). Synthetic data only.
\set ON_ERROR_STOP 1
select id as st from stores where name='My Store' \gset
insert into auth.users (id,email,email_confirmed_at) values ('00000000-0000-0000-0000-0000000000f1','lea@shop.ph',now());
insert into store_members (store_id,user_id,role) values (:'st','00000000-0000-0000-0000-0000000000f1','cashier');
insert into products (id,store_id,name,quantity,price,cost_price) values
 ('11000000-0000-0000-0000-000000000001',:'st','Soap',10,20,12),
 ('11000000-0000-0000-0000-000000000002',:'st','Sardines',10,30,22);
create function pg_temp.sell(items jsonb, pays jsonb, disc numeric default 0, off boolean default false, shift uuid default null) returns uuid language sql as $$
  select record_sale_v3((select store_id from store_members where user_id=auth.uid()), items, pays, disc, '', '', gen_random_uuid(), shift, null, off) $$;
grant execute on function pg_temp.sell(jsonb,jsonb,numeric,boolean,uuid) to authenticated;
\set soap '11000000-0000-0000-0000-000000000001'

set request.jwt.claim.sub='00000000-0000-0000-0000-0000000000f1'; set role authenticated;
-- arithmetic the server must not take on trust
select t_assert(t_fails($q$select pg_temp.sell('[{"product_id":"11000000-0000-0000-0000-000000000001","quantity":6,"unit_price":20,"line_total":120},{"product_id":"11000000-0000-0000-0000-000000000001","quantity":6,"unit_price":20,"line_total":120}]','[{"method":"cash","amount":240}]')$q$), 'Same product on two lines cannot oversell');
select t_assert(t_fails($q$select pg_temp.sell('[{"product_id":"11000000-0000-0000-0000-000000000001","quantity":2,"unit_price":20,"line_total":1}]','[{"method":"cash","amount":1}]')$q$), 'Line total must match price x quantity');
select t_assert(t_fails($q$select pg_temp.sell('[{"product_id":"11000000-0000-0000-0000-000000000001","quantity":1,"unit_price":20,"line_total":20}]','[{"method":"cash","amount":0}]',500)$q$), 'Discount larger than the sale is refused');
select t_assert(t_fails($q$select pg_temp.sell('[{"product_id":"11000000-0000-0000-0000-000000000001","quantity":1,"unit_price":20,"line_total":20}]','[{"method":"gcash","amount":50}]')$q$), 'GCash cannot be over-paid');
select t_assert(t_fails($q$select pg_temp.sell('[{"product_id":"11000000-0000-0000-0000-000000000001","quantity":1,"unit_price":"NaN","line_total":"NaN"}]','[{"method":"cash","amount":"NaN"}]')$q$), 'NaN is not a price');
select t_assert((select quantity from pos_products where id=:'soap')=10, 'Refused sales leave stock untouched');
-- cash and change
select pg_temp.sell('[{"product_id":"11000000-0000-0000-0000-000000000001","quantity":1,"unit_price":20,"line_total":20}]','[{"method":"cash","amount":20,"tendered":100,"change":80}]') as c1 \gset
select t_assert((select tendered=100 and change_amt=80 from sales where id=:'c1'), 'Sale stores cash tendered and change');
select pg_temp.sell('[{"product_id":"11000000-0000-0000-0000-000000000001","quantity":1,"unit_price":20,"line_total":20}]','[{"method":"cash","amount":100}]') as c2 \gset
select t_assert((select amount=20 and tendered=100 and change_amt=80 from payments where sale_id=:'c2'), 'Cash above the total is recorded as change, not drawer money');
select pg_temp.sell('[{"product_id":"11000000-0000-0000-0000-000000000001","quantity":2,"unit_price":20,"line_total":40}]','[{"method":"gcash","amount":25},{"method":"cash","amount":15,"tendered":20,"change":5}]') as c3 \gset
select t_assert((select payment='split' and tendered=20 and change_amt=5 from sales where id=:'c3'), 'Split payment keeps the cash change');
-- offline sales are never thrown away
select pg_temp.sell('[{"product_id":"19999999-0000-0000-0000-000000000009","name":"Old candy","sku":"C1","quantity":2,"unit_price":5,"line_total":10}]','[{"method":"cash","amount":10}]',0,true) as o1 \gset
select t_assert((select needs_review and review_reason like '%Old candy was deleted%' from sales where id=:'o1'), 'Offline sale of a deleted product is kept and flagged');
select t_assert((select name='Old candy' and product_id is null from pos_sale_items where sale_id=:'o1'), '...with its name kept on the line');
select pg_temp.sell('[{"product_id":"11000000-0000-0000-0000-000000000002","quantity":12,"unit_price":30,"line_total":360}]','[{"method":"cash","amount":360}]',0,true) as o2 \gset
select t_assert((select needs_review and review_reason='oversold Sardines (had 10, sold 12)' from sales where id=:'o2'), 'Offline oversell is kept with a readable reason');
select t_assert(t_fails(format('select mark_sale_reviewed(%L)', :'o2')), 'Cashier cannot clear a review flag');
-- cash shift
reset role;
insert into cash_drawers (id,store_id,name) values ('22000000-0000-0000-0000-000000000001',:'st','Till 2');
set role authenticated;
select t_assert(t_fails(format($q$insert into cash_shifts (store_id,drawer_id,staff_name,opening_float,status,counted_cash) values (%L,'22000000-0000-0000-0000-000000000001','x',0,'closed',900)$q$, :'st')), 'A shift cannot be created already closed');
insert into cash_shifts (id,store_id,drawer_id,staff_name,opening_float) values ('33000000-0000-0000-0000-000000000001',:'st','22000000-0000-0000-0000-000000000001','Lea',500);
select pg_temp.sell('[{"product_id":"11000000-0000-0000-0000-000000000001","quantity":2,"unit_price":20,"line_total":40}]','[{"method":"cash","amount":40}]',0,false,'33000000-0000-0000-0000-000000000001') as sh1 \gset
insert into cash_movements (store_id,shift_id,type,amount,reason) values (:'st','33000000-0000-0000-0000-000000000001','out',100,'ice');
select t_assert(t_fails($q$update cash_shifts set opening_float=0 where id='33000000-0000-0000-0000-000000000001'$q$), 'Opening float cannot be changed later');
update cash_shifts set status='closed', expected_cash=1, counted_cash=430, variance=429 where id='33000000-0000-0000-0000-000000000001';
select t_assert((select expected_cash=440 and variance=-10 from cash_shifts where id='33000000-0000-0000-0000-000000000001'), 'Server works out expected cash (500+40-100) and the shortage');
select t_assert(t_fails($q$update cash_shifts set counted_cash=440, variance=0 where id='33000000-0000-0000-0000-000000000001'$q$), 'A closed shift cannot be edited');
select t_assert(t_fails($q$update cash_shifts set status='open' where id='33000000-0000-0000-0000-000000000001'$q$), 'A closed shift cannot be reopened');
select pg_temp.sell('[{"product_id":"11000000-0000-0000-0000-000000000001","quantity":1,"unit_price":20,"line_total":20}]','[{"method":"cash","amount":20}]',0,true,'33000000-0000-0000-0000-000000000001') as late \gset
select t_assert((select needs_review from sales where id=:'late'), 'Sale arriving after its shift closed is flagged');
reset role;

-- ===== owner: product history =====
set request.jwt.claim.sub='00000000-0000-0000-0000-00000000000a'; set role authenticated;
insert into products (id,store_id,name,quantity,price,cost_price) values ('11000000-0000-0000-0000-0000000000a1',:'st','Vinegar',3,1250.5,9);
select t_assert((select count(*)=1 and min(detail)='3 @ ₱1,250.50 (cost ₱9.00)' and min(user_id::text)=auth.uid()::text from history where name='Vinegar' and type='add'), 'Adding a product writes its history line, with who did it');
update products set price=12, category='Sauces' where id='11000000-0000-0000-0000-0000000000a1';
select t_assert((select count(*)=2 and bool_or(detail='Price ₱1,250.50 → ₱12.00') and bool_or(detail like 'Category % → Sauces') from history where name='Vinegar' and type='edit'), 'A price and category edit writes both lines');
update products set quantity=2, low_stock=1 where id='11000000-0000-0000-0000-0000000000a1';
select t_assert((select count(*)=2 from history where name='Vinegar' and type='edit'), 'Other edits do not add price lines');
delete from products where id='11000000-0000-0000-0000-0000000000a1';
select t_assert((select count(*)=1 from history where name='Vinegar' and type='remove'), 'Deleting a product writes its history line');
insert into products (store_id,name,quantity,price) values (:'st','Csv A',1,1),(:'st','Csv B',1,1),(:'st','Csv C',1,1);
select t_assert((select count(*)=1 from history where name='3 products' and detail='Imported from CSV'), 'An import writes one line, not one per product');
delete from products where name like 'Csv _';
reset role;

-- ===== owner: subscription fields =====
set request.jwt.claim.sub='00000000-0000-0000-0000-00000000000a'; set role authenticated;
update stores set name='Renamed Store', settings='{"shopName":"Renamed"}' where id=:'st';
select t_assert((select name='Renamed Store' and settings->>'shopName'='Renamed' from stores where id=:'st'), 'Owner can change the store name and receipt settings');
select t_assert(t_fails(format($q$update stores set plan='pro' where id=%L$q$, :'st')), 'Owner cannot change their own plan');
select t_assert(t_fails(format($q$update stores set trial_ends_at=now()+interval '10 years' where id=%L$q$, :'st')), 'Owner cannot extend their own trial');
select t_assert(t_fails(format($q$delete from stores where id=%L$q$, :'st')), 'Owner cannot delete the store row directly');
insert into suppliers (name) values ('From old app');
select t_assert((select store_id=:'st' from suppliers where name='From old app'), 'A save without a store goes to the only store the login has');
select t_assert((select create_store('Second Shop') is not null), 'Creating a store still works');
select t_assert(t_fails($q$insert into suppliers (name) values ('Which store?')$q$), 'With two stores, a save without a store is refused');
reset role;

-- ===== owner: purchase orders =====
set request.jwt.claim.sub='00000000-0000-0000-0000-00000000000a'; set role authenticated;
select mark_sale_reviewed(:'o2');
select t_assert((select not needs_review and review_reason<>'' from sales where id=:'o2'), 'Owner clears the flag, the reason stays');
\set sup '60000000-0000-0000-0000-000000000001'
select save_po(:'st',null,:'sup','first','[{"product_id":"11000000-0000-0000-0000-000000000001","name":"Soap","quantity":5,"unit_cost":11}]') as po \gset
select t_assert(t_fails(format($q$select save_po(%L,%L,%L,'edit','[{"product_id":"11000000-0000-0000-0000-000000000001","name":"Soap","quantity":7,"unit_cost":11},{"name":"Bad","quantity":1.5}]')$q$, :'st',:'po',:'sup')), 'Bad line refuses the whole PO edit');
select t_assert((select notes='first' from purchase_orders where id=:'po') and (select sum(quantity_ordered)=5 from purchase_order_items where po_id=:'po'), '...and the saved PO keeps its original lines');
select quantity as before from products where id=:'soap' \gset
select receive_po(:'po') = 1 as received;
select t_assert(t_fails(format($q$select save_po(%L,%L,%L,'x','[{"name":"y","quantity":1}]')$q$, :'st',:'po',:'sup')), 'A received PO cannot be edited');
select t_assert(t_fails(format($q$update purchase_orders set status='draft' where id=%L$q$, :'po')), 'A received PO cannot go back to draft');
select t_assert(t_fails(format($q$delete from purchase_orders where id=%L$q$, :'po')), 'A received PO cannot be deleted');
select t_assert((select quantity from products where id=:'soap')=:before+5, 'PO stock was added exactly once');
reset role;
-- ===== another store, and account deletion =====
set request.jwt.claim.sub='00000000-0000-0000-0000-00000000000b'; set role authenticated;
select t_assert(t_fails(format($q$select save_po(%L,null,%L,'','[{"name":"y","quantity":1}]')$q$, :'st',:'sup')), 'Another store cannot save POs here');
select t_assert(t_fails(format('select mark_sale_reviewed(%L)', :'late')), 'Another store cannot review sales here');
reset role;
delete from auth.users where id='00000000-0000-0000-0000-0000000000f1';
select t_assert((select user_id is null and variance=-10 from cash_shifts where id='33000000-0000-0000-0000-000000000001'), 'Deleting a login keeps its closed shifts');
begin; delete from stores where id=:'st'; select t_assert((select count(*) from purchase_orders where store_id=:'st')=0, 'A whole store can still be deleted'); rollback;
select 'ALL TESTS PASSED' as result;
